import SwiftUI
import HouseholdClient

struct PlacementEntryView: View {
    @ObservedObject var model: PlacementFeatureModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var retireReview = false
    @State private var discardCapture = false
    private enum Anchor: Hashable { case review, notice, saved, capture, outcome, retry, current, reports }
    @AccessibilityFocusState private var focus: Anchor?

    var body: some View {
        ScrollViewReader { proxy in
            placementForm(using: proxy)
                .toolbar {
                    if model.authorized, model.reviewed == nil, model.selected != nil || model.canManage {
                        ToolbarItem(placement: .topBarTrailing) { destinations(using: proxy) }
                    }
                }
                .onChange(of: model.reviewed != nil) { _, reviewing in
                    if reviewing { reveal(.review, using: proxy) }
                }
                .onChange(of: model.notice) { _, notice in
                    if notice != nil { reveal(.notice, using: proxy) }
                }
        }
        .navigationTitle(PlacementCopy.text("Store order outcomes"))
        .accessibilityIdentifier("placement.home")
        .task { await model.load() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                model.enforceRuntime()
            }
        }
        .onDisappear { model.invalidate(); retireReview = false; discardCapture = false }
        .confirmationDialog(PlacementCopy.text("Retire this local reconciliation attempt?"), isPresented: $retireReview, titleVisibility: .visible) {
            Button(PlacementCopy.text("Check status and retire local attempt"), role: .destructive) {
                Task { await model.retireReconciliationAfterStatusReview() }
            }
        } message: {
            Text(PlacementCopy.text("The current report status will be checked first. Retiring this local attempt does not undo a received decision or prove which action resolved the report."))
        }
        .confirmationDialog(PlacementCopy.text("Discard this unused local snapshot?"), isPresented: $discardCapture, titleVisibility: .visible) {
            Button(PlacementCopy.text("Discard unused local snapshot"), role: .destructive) {
                Task { await model.discardUnreportedCapture() }
            }
        } message: {
            Text(PlacementCopy.text("Only this unreported local snapshot will be removed. A sealed placement report cannot be discarded or given a new action identity. This does not cancel a retailer order."))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.invalidate() }
            if phase == .active { Task { await model.load() } }
        }
    }

    private func reveal(_ anchor: Anchor, using proxy: ScrollViewProxy) {
        guard model.authorized else { return }
        proxy.scrollTo(anchor, anchor: .top)
        focus = anchor
    }

    /// Moving between sections never starts a refresh or changes a saved report.
    private func destinations(using proxy: ScrollViewProxy) -> some View {
        Menu {
            Button(PlacementCopy.text("My captured snapshots")) { reveal(.saved, using: proxy) }
            if let selected = model.selected {
                Button(PlacementCopy.text("Original captured shop")) { reveal(.capture, using: proxy) }
                Button(PlacementCopy.text(selected.report == nil ? "After checking with the retailer" : "My placement report")) {
                    reveal(.outcome, using: proxy)
                }
            }
            if model.canManage {
                if model.pendingReview != nil {
                    Button(PlacementCopy.text("Original reconciliation action")) { reveal(.retry, using: proxy) }
                }
                Button(PlacementCopy.text("Current shopper's checkout snapshot")) { reveal(.current, using: proxy) }
                Button(PlacementCopy.text("Reports for the current shopper")) { reveal(.reports, using: proxy) }
            }
        } label: {
            Label(PlacementCopy.text("Jump to a section"), systemImage: "list.bullet")
        }
        .disabled(model.busy)
        .accessibilityIdentifier("placement.sections")
    }

    private func placementForm(using proxy: ScrollViewProxy) -> some View {
        WorkingForm {
            Section {
                if model.reviewed == nil {
                    HistoryPanel(PlacementCopy.text("Report what happened outside this app"),
                                 detail: PlacementCopy.text("This app records a person's report. It does not verify an order, charge, payment or cancellation with the retailer."),
                                 pose: .date)
                } else {
                    Text(PlacementCopy.text("This app records a person's report. It does not verify an order, charge, payment or cancellation with the retailer."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            if model.authorized {
                if let notice = model.notice {
                    Section {
                        Text(notice).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("placement.notice")
                            .accessibilityFocused($focus, equals: .notice).id(Anchor.notice)
                    }
                }
                if model.busy { ProgressView(PlacementCopy.text("Checking placement records…")) }
                if let review = model.reviewed { reviewSection(review) }
                else {
                    localRecords(using: proxy)
                    if let selected = model.selected { selectedRecord(selected).privacySensitive() }
                    if model.canManage {
                        if let pending = model.pendingReview { reconciliationRetry(pending).privacySensitive() }
                        currentShopSection.privacySensitive()
                        reconciliationSection.privacySensitive()
                    }
                }
            } else {
                Section {
                    Text(PlacementCopy.text("Open your enrolled adult household account to view your saved placement records."))
                    Button(PlacementCopy.text("Open my saved placement records")) { Task { await model.load() } }
                        .frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder private func localRecords(using proxy: ScrollViewProxy) -> some View {
        Section {
            Button { Task { await model.load() } } label: {
                ShopActionLabel(PlacementCopy.text("Reload my saved snapshots"), systemImage: "arrow.clockwise")
            }
            .disabled(model.busy)
            .accessibilityFocused($focus, equals: .saved).id(Anchor.saved)
            if !model.busy, model.notice == nil, model.saved.isEmpty {
                Text(PlacementCopy.text("No saved snapshots for this account on this iPhone."))
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.saved.reversed(), id: \.id) { record in
                let selected = model.selected?.id == record.id
                Button {
                    if !selected { model.selectSaved(id: record.id) }
                    if model.selected?.id == record.id { reveal(.capture, using: proxy) }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: record.capture.snapshot.lines.first?.originalItem ?? PlacementCopy.text("Captured shop snapshot"))
                                .font(Theme.editorialFont(.headline)).foregroundStyle(Theme.ink)
                            Spacer(minLength: 6)
                            if selected {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        Text(String(format: PlacementCopy.text("Captured %@"), PlacementCopy.date(record.capture.capturedAt)))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        if let status = record.status { Text(PlacementCopy.outcome(status.state)) }
                        else if let receipt = record.receipt { Text(PlacementCopy.outcome(receipt.disposition)) }
                        else if record.report != nil { Text(PlacementCopy.text("Report awaiting confirmation")) }
                        else { Text(PlacementCopy.text("Saved locally · not reported placed")) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .disabled(model.busy)
                .listRowBackground(selected ? DinnerTint.sage : Theme.surface)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .privacySensitive()
                .accessibilityIdentifier("placement.openCapture")
            }
        } header: {
            HistoryHeading(PlacementCopy.text("My captured snapshots"), symbol: "iphone")
        } footer: {
            if model.canManage {
                Text(PlacementCopy.text("Capture the reviewed shop before leaving for checkout. Your saved snapshot can be reviewed without loading the current shopper's private basket."))
            } else {
                Text(PlacementCopy.text("Only the assigned shopper can save a new snapshot. You can reopen your own copies here."))
            }
        }
    }
    @ViewBuilder private func selectedRecord(_ record: PlacementLocalRecord) -> some View {
        Section {
            capturedIdentity(record.capture)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets())
                .accessibilityFocused($focus, equals: .capture).id(Anchor.capture)
            if let report = record.report {
                LabeledContent(PlacementCopy.text("Reported occurrence time"), value: PlacementCopy.date(report.occurredAt))
            }
            PlacementShopFacts(quote: record.capture.snapshot.quote, lines: record.capture.snapshot.lines)
            PlacementMealFacts(meals: record.capture.snapshot.meals ?? [])
        } header: {
            HistoryHeading(PlacementCopy.text("Original captured shop"), symbol: "doc.text")
        }
        if let receipt = record.receipt {
            Section {
                Text(PlacementCopy.outcome(receipt.disposition)).font(.headline)
                    .accessibilityFocused($focus, equals: .outcome).id(Anchor.outcome)
                LabeledContent(PlacementCopy.text("Report reference"), value: receipt.reportId).font(.caption).textSelection(.enabled)
                Text(PlacementCopy.text("This receipt confirms how the app handled your report. It does not confirm retailer placement or a charge."))
                    .font(.footnote)
            } header: {
                HistoryHeading(PlacementCopy.text("Your report receipt"), symbol: "doc.plaintext")
            }
        } else if let report = record.report {
            Section {
                LabeledContent(PlacementCopy.text("Reported occurrence time"), value: PlacementCopy.date(report.occurredAt))
                    .accessibilityFocused($focus, equals: .outcome).id(Anchor.outcome)
                Text(PlacementCopy.text("Retry preserves the same snapshot, assignment version, occurrence time and action identity. No current shop revision is substituted."))
                    .font(.footnote)
                if model.reportWindowExpired {
                    Text(PlacementCopy.text("The original report window has expired. Check its recorded status; no new report identity will be created."))
                }
                if record.status == nil {
                    Button(PlacementCopy.text("Retry this exact placement report")) { Task { await model.retryReport() } }
                        .disabled(!model.canRetryReport).frame(minHeight: 44).accessibilityIdentifier("placement.retryReport")
                }
            } header: {
                HistoryHeading(PlacementCopy.text(record.status == nil ? "Original report awaiting confirmation" : "Original submitted report"),
                               symbol: "doc.text")
            }
        } else {
            Section {
                Text(PlacementCopy.text("Saving a snapshot, sharing a list, or opening a retailer does not place an order. Only report placement after you have checked what happened with the retailer."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityFocused($focus, equals: .outcome).id(Anchor.outcome)
                DatePicker(PlacementCopy.text("When I placed this order"), selection: $model.occurredAt)
                    .disabled(model.busy)
                Text(PlacementCopy.text("Use the actual occurrence time. If reporting later or after a shopper transfer, the original captured snapshot and assignment remain attached."))
                    .font(.footnote)
                Button(PlacementCopy.text("Review my placement report")) { model.reviewReport() }
                    .buttonStyle(PrimaryAction()).disabled(model.busy || !model.canReport)
                    .accessibilityIdentifier("placement.reviewReport")
                Button(PlacementCopy.text("Discard unused local snapshot"), role: .destructive) { discardCapture = true }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("placement.discardCapture")
            } header: {
                HistoryHeading(PlacementCopy.text("After checking with the retailer"), symbol: "clock")
            }
        }
        if record.report != nil {
            Section {
                Button(PlacementCopy.text("Check my original report status")) { Task { await model.refreshReporterStatus() } }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("placement.reportStatus")
                Text(PlacementCopy.text("Status checks use the original report identity. An expired retry is not replaced with a new action."))
                    .font(.footnote)
            }
        }
        if let status = record.status {
            Section {
                Text(PlacementCopy.outcome(status.state))
                LabeledContent(PlacementCopy.text("Reported occurrence time"), value: PlacementCopy.date(status.occurredAt))
                LabeledContent(PlacementCopy.text("Received by this app"), value: PlacementCopy.date(status.receivedAt))
                Text(PlacementCopy.text("This status contains your report's disposition, not another shopper's current budget or basket."))
                    .font(.footnote)
            } header: {
                HistoryHeading(PlacementCopy.text("Current status of my report"), symbol: "clock.arrow.circlepath")
            }
        }
    }
    @ViewBuilder private var currentShopSection: some View {
        Section {
            Button { Task { await model.refreshCurrent() } } label: {
                ShopActionLabel(PlacementCopy.text("Refresh current shopper facts"), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy).accessibilityIdentifier("placement.refreshCurrent")
            .accessibilityFocused($focus, equals: .current).id(Anchor.current)
            Text(PlacementCopy.text("This separate online check requires current shopper access. A saved report never grants that access."))
                .font(.footnote)
            if let current = model.currentShop {
                Text(PlacementCopy.phase(current.phase)).font(.headline)
                DisclosureGroup(PlacementCopy.text("Shop reference and revisions")) {
                    LabeledContent(PlacementCopy.text("Shop reference"), value: current.shopId).textSelection(.enabled)
                    LabeledContent(PlacementCopy.text("Current shop revision"), value: current.shopRevision.formatted())
                    LabeledContent(PlacementCopy.text("Current shopper assignment version"), value: current.authorityEpoch.formatted())
                    if let frozen = current.frozenRevision {
                        LabeledContent(PlacementCopy.text("Current frozen revision"), value: frozen.formatted())
                    }
                }
                PlacementShopFacts(quote: current.quote, lines: current.lines)
                PlacementMealFacts(meals: current.meals ?? [])
                Button(PlacementCopy.text("Review this snapshot for offline reporting")) { model.reviewCapture() }
                    .buttonStyle(PrimaryAction()).disabled(model.busy || !model.canCapture)
                    .accessibilityIdentifier("placement.reviewCapture")
            }
        } header: {
            HistoryHeading(PlacementCopy.text("Current shopper's checkout snapshot"), symbol: "basket")
        }
    }
    @ViewBuilder private var reconciliationSection: some View {
        Section {
            Button { Task { await model.loadReports() } } label: {
                ShopActionLabel(PlacementCopy.text("Refresh pending placement reports"), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy).accessibilityIdentifier("placement.loadReports")
            .accessibilityFocused($focus, equals: .reports).id(Anchor.reports)
            Text(PlacementCopy.text("Review the complete reported snapshot against the current frozen shop before applying it. A different snapshot cannot silently place the current basket."))
                .font(.footnote)
            if let page = model.reportPage {
                if !model.busy, model.reports.isEmpty, model.reportCursor == nil {
                    Text(PlacementCopy.text("No pending reports for this pickup."))
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent(PlacementCopy.text("Current shop revision"), value: page.shopRevision.formatted())
                LabeledContent(PlacementCopy.text("Current shopper assignment version"), value: page.authorityEpoch.formatted())
                Text(PlacementCopy.phase(page.phase))
                LabeledContent(PlacementCopy.text("Current frozen revision"), value: page.frozenRevision?.formatted() ?? PlacementCopy.text("No frozen revision"))
                ForEach(model.reports, id: \.reportId) { report in
                    let matchesFrozenShop = page.matchesFrozenBasket(report)
                    DisclosureGroup {
                        PlacementReportedFacts(report: report)
                        if !matchesFrozenShop {
                            Text(PlacementCopy.text("This report does not match the current frozen revision. It cannot be applied to the current basket."))
                                .font(.subheadline).foregroundStyle(Theme.warning)
                        }
                        Button(PlacementCopy.text("Review applying this report")) { model.reviewReconciliation(report, choice: .apply) }
                            .disabled(model.busy || model.pendingReview != nil || !matchesFrozenShop)
                            .frame(minHeight: 44).accessibilityIdentifier("placement.reviewApply")
                        Button(PlacementCopy.text("Review rejecting this report")) { model.reviewReconciliation(report, choice: .reject) }
                            .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("placement.reviewReject").disabled(model.pendingReview != nil)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(PlacementCopy.text("Pending placement report")).font(.headline)
                            Text(PlacementCopy.text(matchesFrozenShop ? "Matches the current frozen basket" : "Does not match a current frozen basket"))
                                .foregroundStyle(matchesFrozenShop ? Theme.ink : Theme.warning)
                                .accessibilityIdentifier("placement.reportMatch." + report.reportId)
                            if let first = report.snapshot.lines.first {
                                LabeledContent(PlacementCopy.text("First reported item"), value: first.originalItem)
                            }
                            Text(PlacementCopy.date(report.occurredAt)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                if model.reportCursor != nil {
                    Button(PlacementCopy.text("Load more placement reports")) { Task { await model.loadReports(more: true) } }
                        .disabled(model.busy).frame(minHeight: 44)
                }
            }
        } header: {
            HistoryHeading(PlacementCopy.text("Reports for the current shopper"), symbol: "tray")
        }
    }
    @ViewBuilder private func reconciliationRetry(_ pending: PlacementLocalReview) -> some View {
        Section {
            Text(pending.intent.choice == .apply ? PlacementCopy.text("Apply the reviewed report to this app shop") : PlacementCopy.text("Reject applying this report to this app shop"))
                .font(.headline).fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($focus, equals: .retry).id(Anchor.retry)
            LabeledContent(PlacementCopy.text("Shop revision originally reviewed"), value: pending.intent.base.shopRevision.formatted())
            LabeledContent(PlacementCopy.text("Shopper assignment originally reviewed"), value: pending.intent.base.authorityEpoch.formatted())
            LabeledContent(PlacementCopy.text("Frozen revision originally reviewed"), value: pending.currentSnapshot.frozenRevision?.formatted() ?? PlacementCopy.text("No frozen revision"))
            LabeledContent(PlacementCopy.text("Original retry window ends"), value: PlacementCopy.date(pending.intent.replayWindow.expiresAt))
            PlacementReportedFacts(report: pending.intent.report)
            if let receipt = pending.receipt {
                Text(PlacementCopy.outcome(receipt.disposition))
                Text(PlacementCopy.text("The app confirmed this reviewed decision. This is not retailer verification."))
            }
            if let status = pending.status {
                LabeledContent(PlacementCopy.text("Current report status"), value: PlacementCopy.outcome(status.report.state))
                Text(PlacementCopy.text("A current status and the original action receipt are different evidence. A handled report is not sent again."))
                    .font(.footnote)
                if status.report.resolutionClientKey == pending.intent.id {
                    Text(PlacementCopy.text("The recorded resolution identifies this original reconciliation action."))
                } else if status.report.state != "pending_reconciliation" {
                    Text(PlacementCopy.text("A resolution is recorded, but this status does not identify your original action as its cause."))
                }
            }
            if model.reviewWindowExpired {
                Text(PlacementCopy.text("The original reconciliation window has expired. Check status before explicitly reviewing any new action."))
            }
            if pending.retired { Text(PlacementCopy.text("This local reconciliation attempt was retired after status review.")) }
            else {
                Button(PlacementCopy.text("Retry this exact reconciliation")) { Task { await model.retryReconciliation() } }
                    .disabled(!model.canRetryReconciliation)
                    .frame(minHeight: 44).accessibilityIdentifier("placement.retryReconciliation")
                Button(PlacementCopy.text("Check reconciliation status")) { Task { await model.refreshReconciliationStatus() } }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("placement.reconciliationStatus")
                Button(PlacementCopy.text("Review retiring this local attempt"), role: .destructive) { retireReview = true }
                    .disabled(model.busy).frame(minHeight: 44)
            }
        } header: {
            HistoryHeading(PlacementCopy.text("Original reconciliation action"), symbol: "arrow.counterclockwise")
        }
    }
    private func actionName(for review: PlacementReview) -> String {
        switch review {
        case .capture: PlacementCopy.text("Save a local checkout snapshot")
        case .report: PlacementCopy.text("Report external placement")
        case .reconcile(_, _, let choice):
            choice == .apply ? PlacementCopy.text("Apply the reviewed report to this app shop")
                             : PlacementCopy.text("Reject applying this report to this app shop")
        }
    }

    @ViewBuilder private func reviewSection(_ review: PlacementReview) -> some View {
        let action = actionName(for: review)
        Section {
            Text(action).marketJournalTitle(.title2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($focus, equals: .review).id(Anchor.review)
            switch review {
            case .capture(let shop):
                LabeledContent(PlacementCopy.text("Original shop revision"), value: shop.shopRevision.formatted())
                LabeledContent(PlacementCopy.text("Original shopper assignment version"), value: shop.authorityEpoch.formatted())
                PlacementShopFacts(quote: shop.quote, lines: shop.lines)
                PlacementMealFacts(meals: shop.meals ?? [])
                Text(PlacementCopy.text("This saves a dated snapshot on this iPhone. It does not report an order as placed."))
            case .report(let intent):
                LabeledContent(PlacementCopy.text("Reported occurrence time"), value: PlacementCopy.date(intent.occurredAt))
                    .font(.headline).monospacedDigit()
                capturedIdentity(intent.prepared)
                PlacementShopFacts(quote: intent.prepared.snapshot.quote, lines: intent.prepared.snapshot.lines)
                PlacementMealFacts(meals: intent.prepared.snapshot.meals ?? [])
                Text(PlacementCopy.text("If the shop or shopper changed, the report remains separately attributed for the current shopper to reconcile."))
            case .reconcile(let page, let report, _):
                LabeledContent(PlacementCopy.text("Current shop revision"), value: page.shopRevision.formatted())
                LabeledContent(PlacementCopy.text("Current shopper assignment version"), value: page.authorityEpoch.formatted())
                LabeledContent(PlacementCopy.text("Current frozen revision"), value: page.frozenRevision?.formatted() ?? PlacementCopy.text("No frozen revision"))
                PlacementReportedFacts(report: report)
                Text(PlacementCopy.text("This decision affects the app's placement record. It does not place, cancel or amend a retailer order."))
            }
        } header: {
            HistoryHeading(PlacementCopy.text("Review this exact action"), symbol: "list.clipboard")
        }
        .privacySensitive()
        Section {
            Text(action).font(.headline).fixedSize(horizontal: false, vertical: true)
            Toggle(PlacementCopy.text("I reviewed this snapshot, time and action"), isOn: $model.approved)
                .toggleStyle(LabeledRowToggleStyle()).disabled(model.busy)
            Button(PlacementCopy.text("Confirm reviewed action")) { Task { await model.applyReviewed() } }
                .buttonStyle(PrimaryAction()).disabled(!model.canApply).accessibilityIdentifier("placement.applyReviewed")
            Button(PlacementCopy.text("Return without applying")) { model.cancelReview() }
                .disabled(model.busy).frame(minHeight: 44)
        }
    }
    private func capturedIdentity(_ capture: PlacementPreparedSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(PlacementCopy.text("Captured on this iPhone"), value: PlacementCopy.date(capture.capturedAt))
                .font(.headline)
            LabeledContent(PlacementCopy.text("Shop reference"), value: capture.snapshot.shopId)
            LabeledContent(PlacementCopy.text("Original shop revision"), value: capture.snapshot.shopRevision.formatted())
            LabeledContent(PlacementCopy.text("Original shopper assignment version"), value: capture.snapshot.authorityEpoch.formatted())
            Divider()
            LabeledContent(PlacementCopy.text("Original retry window ends"), value: PlacementCopy.date(capture.replayWindow.expiresAt))
            Text(PlacementCopy.text("If the retry window expires, a missing receipt is not proof that placement failed. Check the original report status before deciding what happened."))
                .foregroundStyle(Theme.secondary)
        }
        .font(.subheadline).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .shopPaper().privacySensitive()
    }
}

struct PlacementReportedFacts: View {
    let report: PlacementPendingReport
    var body: some View {
        Group {
            LabeledContent(PlacementCopy.text("Report reference"), value: report.reportId).font(.caption).textSelection(.enabled)
            LabeledContent(PlacementCopy.text("Reported occurrence time"), value: PlacementCopy.date(report.occurredAt))
            LabeledContent(PlacementCopy.text("Received by this app"), value: PlacementCopy.date(report.receivedAt))
            LabeledContent(PlacementCopy.text("Original shop revision"), value: report.reportedRevision.formatted())
            LabeledContent(PlacementCopy.text("Original shopper assignment version"), value: report.reportedAuthorityEpoch.formatted())
            LabeledContent(PlacementCopy.text("Original snapshot saved"), value: PlacementCopy.date(report.snapshotCreatedAt))
            PlacementShopFacts(quote: report.snapshot.quote, lines: report.snapshot.lines)
            PlacementBudgetFacts(budget: report.snapshot.budget)
            ForEach(report.snapshot.mealRefs ?? [], id: \.occurrenceId) { meal in
                LabeledContent(PlacementCopy.text("Original meal reference"), value: meal.occurrenceId).font(.caption)
                LabeledContent(PlacementCopy.text("Original meal revision"), value: meal.revision.formatted())
            }
            Text(PlacementCopy.text("The original reported basket and time are preserved separately from the current shop."))
                .font(.footnote)
        }
    }
}
