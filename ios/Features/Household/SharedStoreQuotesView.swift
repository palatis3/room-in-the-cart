import SwiftUI
import CoreDomain
import HouseholdClient

struct SharedStoreQuotesView: View {
    @ObservedObject var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var openedScope: StoreQuoteScope?
    @State private var model: SharedStoreQuotesModel?
    private var scope: StoreQuoteScope? { household.storeQuoteScope }
    var body: some View {
        Group {
            if let model, model.scope == scope { SharedStoreQuotesContent(model: model, household: household).id(model.scope) }
            else { ContentUnavailableView(StoreQuoteCopy.text("Two entered store quotes"), systemImage: "lock", description: Text(StoreQuoteCopy.text("Select a shared shop and refresh your adult budget access."))) }
        }
        .navigationTitle(StoreQuoteCopy.text("Two store quotes"))
        .task(id: scope) { await open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model?.invalidate(); model = nil }
            else { Task { await open() } }
        }
        .onDisappear { model?.invalidate() }
    }
    @MainActor private func open() async {
        model?.invalidate(); model = nil
        if let openedScope, scope != openedScope { dismiss(); return }
        guard let scope, let service = household.service else { return }
        openedScope = scope
        let next = SharedStoreQuotesModel(scope: scope, service: service, store: household.storeQuotesPendingStore, runtime: { self.scope })
        model = next; await next.load()
    }
}
private struct SharedStoreQuoteDraft {
    var store = DinnerStoreDraft()
    var cap = ""
    var capScope = "wholeCheckout"
    var eligibilityReviewed = false
}

private struct SharedStoreQuotesContent: View {
    @ObservedObject var model: SharedStoreQuotesModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var household: HouseholdModel
    @State private var first = SharedStoreQuoteDraft()
    @State private var second = SharedStoreQuoteDraft()
    @State private var openedSplit: UUID?
    @State private var suggestedSplit: StoreQuotePage.Pair?
    @State private var splitIssue: String?
    @State private var checkedSplitAccess: UUID?
    private var permitsSplit: Bool {
        model.live && membership.model(for: household.membershipSession)?.hasPaidAccess == true
    }
    @State private var expandedPairs: Set<UUID> = []
    @State private var entering = false
    @State private var acknowledgedReviewID: UUID?
    @State private var cancelledPrivateReviewID: UUID?
    @State private var clearing = false
    @State private var entryNotice: String?
    @FocusState private var inputFocus: String?
    @AccessibilityFocusState private var reviewFocused: Bool
    @AccessibilityFocusState private var saveReviewFocused: Bool
    @AccessibilityFocusState private var resultFocused: Bool
    @AccessibilityFocusState private var pairFocus: UUID?
    private var displayedNotice: String? { (entering ? entryNotice : nil) ?? splitIssue ?? model.notice }
    var body: some View {
        VStack(spacing: 0) {
            if inputFocus != nil {
                FocusedDoneBar(title: ledgerText("Done"), identifier: ledgerText("Done"),
                               containerIdentifier: "sharedQuotes.keyboardBar") { inputFocus = nil }
            }
            quoteForm
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var quoteForm: some View {
        ScrollViewReader { proxy in
        WorkingForm {
            if let page = model.page, let currency = Currency(rawValue: page.currency) {
                Section {
                    ShopHeading(StoreQuoteCopy.text("Compare the same shopping list"),
                        detail: StoreQuoteCopy.text("Enter prices for the full list at each store. No store is contacted and no order is placed."),
                        pose: .math)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("sharedQuotes.scope")
                    LabeledContent(ht("Revision"), value: page.shopRevision.formatted())
                    LabeledContent(tr("Currency"), value: page.currency)
                    if page.phase == "draft" {
                        Text(StoreQuoteCopy.text(page.shopper
                            ? "As the shopper, you can compare quotes and approve a store for this draft without a planning seat."
                            : "Budget access lets you compare quotes privately. Only a proposal shares the comparison with the shopper, who decides which store to use."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("sharedQuotes.role")
                    }
                    if page.phase != "draft" { Text(StoreQuoteCopy.text("This shop is frozen or placed. Saved proof is read-only; it cannot change the order.")) }
                    if let basis = page.currentBasis {
                        LabeledContent(StoreQuoteCopy.text("Adopted store"), value: basis.store)
                            .font(.headline)
                        LabeledContent(dinnerText("Branch"), value: basis.branch)
                        Text(StoreQuoteCopy.text("Prices from the former store are invalid. Review a fresh checkout quote before freezing."))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
                        if page.shopper { NavigationLink(StoreQuoteCopy.text("Review shared checkout after store choice")) { HouseholdShopView(model: household) }.accessibilityIdentifier("sharedQuotes.reviewCheckout") }
                    }
                }
                Section(StoreQuoteCopy.text("Exact shared basket commitments")) {
                    ForEach(page.commitments) { c in
                        LabeledContent(c.label, value: String(format: StoreQuoteCopy.text("%d whole packs"), c.packs))
                    }
                    if page.commitments.isEmpty { Text(StoreQuoteCopy.text("The assigned shopper must review a shared basket before comparing stores.")) }
                }
                if model.review == nil && !model.hasPending {
                    if entering && page.phase == "draft" { editor(page, currency: currency) }
                    else if page.phase == "draft" {
                        Button(StoreQuoteCopy.text("Enter two store quotes")) { entering = true; entryNotice = nil }
                            .buttonStyle(PrimaryAction())
                            .disabled(page.commitments.isEmpty).accessibilityIdentifier("sharedQuotes.enter")
                    }
                }
                if let review = model.review {
                    Section {
                        reviewFacts(review, page: page)
                        let acknowledged = acknowledgedReviewID == review.id
                        Button {
                            acknowledgedReviewID = acknowledged ? nil : review.id
                        } label: {
                            Label(StoreQuoteCopy.text("I reviewed these exact quotes, conditions, and shared commitments"),
                                  systemImage: acknowledged ? "checkmark.square.fill" : "square")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(acknowledged ? .isSelected : [])
                        .accessibilityIdentifier("sharedQuotes.acknowledged")
                        Button(actionLabel(review)) {
                            Task {
                                guard acknowledgedReviewID == review.id, model.review?.id == review.id else { return }
                                await model.sendReviewed()
                                entering = false; acknowledgedReviewID = nil
                            }
                        }
                        .buttonStyle(PrimaryAction()).disabled(!acknowledged).accessibilityIdentifier("sharedQuotes.confirm")
                        Button(dinnerText("Cancel")) {
                            if review.action == .pairs { cancelledPrivateReviewID = review.id }
                            model.cancelReview()
                            acknowledgedReviewID = nil
                            if let pairID = review.request.pairId {
                                proxy.scrollTo(pairID, anchor: .center)
                                pairFocus = pairID
                            }
                        }
                        .accessibilityIdentifier("sharedQuotes.cancelReview")
                    } header: {
                        Text(StoreQuoteCopy.text("Review exact action")).accessibilityFocused($reviewFocused)
                    }.id("store-quote-review")
                }
                Section(StoreQuoteCopy.text("Saved comparisons and shopper proposals")) {
                    if model.pairs.isEmpty { Text(StoreQuoteCopy.text("No comparisons are available in your current scope.")) }
                    ForEach(model.pairs) { pair in
                        DisclosureGroup(isExpanded: Binding(get: { expandedPairs.contains(pair.id) }, set: { expanded in
                            if expanded { expandedPairs.insert(pair.id) }
                            else {
                                expandedPairs.remove(pair.id)
                                if openedSplit == pair.id { openedSplit = nil }
                            }
                        })) {
                            if let date = serviceDate(pair.savedAt) { Text(date.formatted(date: .complete, time: .shortened)) }
                            SharedStoreQuoteFacts(options: pair.options, commitments: pair.commitments, shopID: page.shopId)
                            if model.live, pair.current(in: page), model.review == nil, !model.hasPending {
                                splitOptions(pair, page: page, currency: currency)
                            }
                            if !pair.current(in: page) { Text(StoreQuoteCopy.text("Earlier revision or shopper assignment. Keep this proof; enter a fresh comparison for the current draft.")) }
                            if pair.own {
                                ForEach(StoreQuoteChoice.allCases, id: \.self) { choice in
                                    Button(selectionLabel(pair.options[choice], shopper: page.shopper)) { Task { acknowledgedReviewID = nil; await model.prepareSelection(pair: pair, choice: choice) } }
                                        .disabled(!model.selectionAllowed(pair, choice: choice))
                                        .accessibilityIdentifier("sharedQuotes.select." + pair.id.uuidString + "." + choice.rawValue)
                                }
                            } else if page.shopper {
                                ForEach(pair.proposals) { proposal in
                                    Button(selectionLabel(pair.options[proposal.choice], shopper: true)) { Task { acknowledgedReviewID = nil; await model.prepareSelection(pair: pair, choice: proposal.choice, proposalID: proposal.id) } }
                                        .disabled(!model.selectionAllowed(pair, choice: proposal.choice))
                                        .accessibilityIdentifier("sharedQuotes.reviewProposal." + pair.id.uuidString + "." + proposal.choice.rawValue)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: pair.options.first.label + " / " + pair.options.second.label)
                                    .font(Theme.editorialFont(.title3))
                                ForEach(StoreQuoteChoice.allCases, id: \.self) { choice in
                                    let option = pair.options[choice]
                                    let comparison = pair.comparison
                                    let total = choice == .first ? comparison.firstTrip : comparison.secondTrip
                                    Text(verbatim: StoreQuoteCopy.optionSummary(option, tripTotal: total))
                                        .font(.subheadline).monospacedDigit()
                                    if pair.proposals.contains(where: { $0.choice == choice }) {
                                        Text(StoreQuoteCopy.format("Proposed branch · %@", option.branch))
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                                    }
                                }
                                if pair.own && pair.proposals.isEmpty {
                                    BrandScopeLabel(StoreQuoteCopy.text("Saved privately by you"), systemImage: "lock")
                                }
                                if !pair.current(in: page) {
                                    Text(StoreQuoteCopy.text("Earlier comparison · read only"))
                                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityFocused($pairFocus, equals: pair.id)
                        }
                        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "sharedQuotes.pair." + pair.id.uuidString))
                        .id(pair.id)
                    }
                    if page.nextCursor != nil { Button(StoreQuoteCopy.text("Load earlier comparisons")) { Task { await model.load(more: true) } } }
                }
                if page.shopper && model.review == nil && !model.hasPending {
                    Section(StoreQuoteCopy.text("Named adult budget access for this shop")) {
                        Text(StoreQuoteCopy.text("Granting access shares this shop's budget and allows private comparisons and proposals. It does not grant meal planning, household administration, a paid seat, or shopper authority."))
                        ForEach(page.adults) { adult in
                            let layout = typeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading))
                                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                            layout {
                                Text(verbatim: adult.label).font(.headline).fixedSize(horizontal: false, vertical: true)
                                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                                Button(adult.enabled ? StoreQuoteCopy.text("Review revoking access") : StoreQuoteCopy.text("Review granting access")) {
                                    Task { acknowledgedReviewID = nil; await model.prepareGrant(adult, enabled: !adult.enabled) }
                                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("sharedQuotes.grant." + adult.id.uuidString.lowercased())
                                    .accessibilityLabel(String(format: StoreQuoteCopy.text(adult.enabled ? "Review revoking budget access from %@" : "Review granting budget access to %@"), adult.label))
                            }
                        }
                    }
                }
            }
            if model.hasPending {
                Section(StoreQuoteCopy.text("Exact saved retry")) {
                    Text(StoreQuoteCopy.text("The result is unconfirmed. Retrying keeps the original identifier and reviewed revision through reconnect or app restart."))
                        .foregroundStyle(Theme.warning)
                    if let pending = model.pending {
                        Text(actionLabel(pending))
                        LabeledContent(StoreQuoteCopy.text("Originally reviewed revision"), value: pending.request.shopRevision.formatted())
                        Button(StoreQuoteCopy.text("Retry exact saved action")) { Task { await model.retry() } }.accessibilityIdentifier("sharedQuotes.retry")
                        DisclosureGroup(StoreQuoteCopy.text("Original reviewed quotes and commitments")) {
                            ForEach(pending.reviewedCommitments) { commitment in LabeledContent(commitment.label, value: String(format:StoreQuoteCopy.text("%d whole packs"),commitment.packs)) }
                            if let options = pending.request.options, !pending.reviewedCommitments.isEmpty { SharedStoreQuoteFacts(options: options, commitments: pending.reviewedCommitments, shopID: pending.shopID) }
                        }.accessibilityIdentifier("sharedQuotes.originalRetryDetails")
                    }
                    Button(StoreQuoteCopy.text("Refresh and clear local retry"), role: .destructive) { clearing = true }
                }.id("store-quote-pending")
            }
            if let notice = displayedNotice {
                Text(notice).accessibilityIdentifier("sharedQuotes.notice").accessibilityFocused($resultFocused).id("store-quote-result")
            }
            if model.busy { ProgressView(ht("Checking service…")) }
            Button(StoreQuoteCopy.text("Refresh store quote access")) {
                Task {
                    entering = false
                    first = .init()
                    second = .init()
                    splitIssue = nil
                    openedSplit = nil
                    await model.load()
                }
            }
                .disabled(!model.live).accessibilityIdentifier("sharedQuotes.refresh")
        }
        .disabled(model.busy || !model.live)
        .workingSurface()
        .scrollDismissesKeyboard(.immediately)
        .sheet(item: $suggestedSplit) { pair in
            SharedAutomaticSplitSheet(model: model, household: household, pair: pair)
        }
        .onChange(of: permitsSplit) { _, allowed in
            checkedSplitAccess = nil
            if !allowed { openedSplit = nil; suggestedSplit = nil }
        }
        .onChange(of: model.review?.id) { previous, id in
            if id != nil { splitIssue = nil; openedSplit = nil }
            reviewFocused = false
            let returnsToEditor = previous != nil && previous == cancelledPrivateReviewID
            cancelledPrivateReviewID = nil
            guard id != nil || returnsToEditor else { return }
            Task { @MainActor in
                await Task.yield()
                guard model.review?.id == id, model.live else { return }
                if id != nil {
                    proxy.scrollTo("store-quote-review", anchor: .top)
                    reviewFocused = true
                } else if entering && !model.hasPending {
                    // Scroll after the long Form has replaced the review with the populated editor.
                    proxy.scrollTo("sharedQuotes.reviewSave", anchor: .center)
                    saveReviewFocused = true
                }
            }
        }
        .onChange(of: model.pending?.id) { _, id in
            guard id != nil else { return }
            Task { @MainActor in
                await Task.yield()
                guard model.pending?.id == id, model.live else { return }
                proxy.scrollTo("store-quote-pending", anchor: .top)
            }
        }
        .onChange(of: displayedNotice) { _, notice in
            resultFocused = false
            guard notice != nil else { return }
            Task { @MainActor in
                await Task.yield()
                guard displayedNotice == notice else { return }
                proxy.scrollTo("store-quote-result", anchor: .center)
                resultFocused = true
            }
        }
        .confirmationDialog(StoreQuoteCopy.text("Clear local retry?"), isPresented: $clearing, titleVisibility: .visible) {
            Button(StoreQuoteCopy.text("Refresh and clear local retry"), role: .destructive) { Task { await model.clearPendingAfterRefresh() } }
        } message: { Text(StoreQuoteCopy.text("Clearing cannot undo a comparison, proposal, grant, or store adoption already received. Review the refreshed household result.")) }
        }
    }
    @ViewBuilder private func splitOptions(_ pair: StoreQuotePage.Pair, page: StoreQuotePage, currency: Currency) -> some View {
        if pair.options.first.branch == pair.options.second.branch && pair.options.first.store == pair.options.second.store {
            Text(StoreQuoteCopy.text("To compare two stops, enter two different stores or branches."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        } else if permitsSplit {
            if openedSplit == pair.id {
                Text(StoreQuoteCopy.text("This estimate stays on this screen. It does not propose a store or change the shared list."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                GrocerySplitPreview(pair: pair, currency: currency)
                    .id("\(pair.id)-\(page.grantRevision)-\(page.authorityEpoch)-\(page.shopRevision)")
                Button(StoreQuoteCopy.text("Close split preview")) { openedSplit = nil }
                    .frame(minHeight: 44)
            } else {
                Button { openSplit(pair, automatic: true) } label: {
                    AutomaticSplitLabel()
                }
                .disabled(!model.canPrepare)
                .accessibilityIdentifier("sharedQuotes.automatic." + pair.id.uuidString)
                Button(dinnerText("Compare a chosen two-store split")) { openSplit(pair, automatic: false) }
                    .frame(minHeight: 44).disabled(!model.canPrepare)
                    .accessibilityIdentifier("sharedQuotes.split." + pair.id.uuidString)
            }
        } else {
            Text(StoreQuoteCopy.text("With a planning seat you can estimate a split between two stops. You can still compare the full list at either store."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("sharedQuotes.splitAccess." + pair.id.uuidString)
            HouseholdDiscoveryLink(household: household, accessibilityID: "sharedQuotes.splitMembership." + pair.id.uuidString, origin: .stores)
            if let member = membership.model(for: household.membershipSession) {
                Button(StoreQuoteCopy.text("Check planning access")) {
                    Task {
                        await member.verifyMembership()
                        if model.live, expandedPairs.contains(pair.id) { checkedSplitAccess = pair.id }
                    }
                }
                .frame(minHeight: 44).disabled(member.isVerifyingMembership)
                if checkedSplitAccess == pair.id && !member.isVerifyingMembership {
                    Text(StoreQuoteCopy.text(member.verificationFailed
                        ? "Couldn’t verify planning access. Reconnect and try again."
                        : "Planning access is still unavailable. Ask the person who pays for the plan to check your assignment."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
    }
    private func openSplit(_ pair: StoreQuotePage.Pair, automatic: Bool) {
        Task {
            openedSplit = nil
            splitIssue = nil
            guard permitsSplit, model.canPrepare else { return }
            let current = await model.recheckSplit(pair)
            guard model.live, expandedPairs.contains(pair.id) else { return }
            if current && permitsSplit {
                if automatic { suggestedSplit = pair }
                else { openedSplit = pair.id }
            } else if !current && model.notice == nil {
                splitIssue = StoreQuoteCopy.text("The quotes or shopping list changed. Refresh access and open a current comparison.")
            }
        }
    }
    @ViewBuilder private func editor(_ page: StoreQuotePage, currency: Currency) -> some View {
        DinnerStoreFields(title: dinnerText("First store"), prefix: "sharedQuotes.first.", draft: $first.store, focus: $inputFocus,
            currency: currency, commitmentRows: page.commitments.map { ($0.id, $0.label) }, showsEligibilityReview: false)
        termsAndCap(first: true, currency: currency)
        DinnerStoreFields(title: dinnerText("Second store"), prefix: "sharedQuotes.second.", draft: $second.store, focus: $inputFocus,
            currency: currency, commitmentRows: page.commitments.map { ($0.id, $0.label) }, showsEligibilityReview: false)
        termsAndCap(first: false, currency: currency)
        Section {
            Button(StoreQuoteCopy.text("Review private comparison save")) {
                do {
                    let options = try EnteredStoreQuoteOptions(first: entered(first, commitments: page.commitments, currency: currency), second: entered(second, commitments: page.commitments, currency: currency))
                    _ = try SharedStoreQuoteMath.compare(options, commitments: page.commitments, shopID: page.shopId)
                    acknowledgedReviewID = nil; entryNotice = nil
                    Task { await model.prepareSave(options) }
                } catch let validation as DinnerDraftValidationError {
                    entryNotice = validation.errorDescription
                } catch { entryNotice = StoreQuoteCopy.text("Enter both stores, branches, sources, dates and valid amounts. Blank costs and unreviewed availability remain unknown.") }
            }.buttonStyle(PrimaryAction())
                .accessibilityIdentifier("sharedQuotes.reviewSave")
                .accessibilityFocused($saveReviewFocused)
                .id("sharedQuotes.reviewSave")
            Button(dinnerText("Cancel")) { entering = false }
        }
    }
    private func termsAndCap(first isFirst: Bool, currency: Currency) -> some View {
        Section(isFirst ? StoreQuoteCopy.text("First store conditions and cap") : StoreQuoteCopy.text("Second store conditions and cap")) {
            Toggle(StoreQuoteCopy.text("Eligibility and price conditions reviewed"), isOn: isFirst ? $first.eligibilityReviewed : $second.eligibilityReviewed)
                .accessibilityIdentifier(isFirst ? "sharedQuotes.first.eligibility" : "sharedQuotes.second.eligibility")
            EnteredQuoteValueField(title: String(format: StoreQuoteCopy.text("Applicable cap in %@, optional"), currency.rawValue), value: isFirst ? $first.cap : $second.cap,
                identifier: isFirst ? "sharedQuotes.first.cap" : "sharedQuotes.second.cap", focus: $inputFocus)
            Picker(StoreQuoteCopy.text("Cap scope"), selection: isFirst ? $first.capScope : $second.capScope) {
                Text(dinnerText("Whole pickup")).tag("wholeCheckout")
                Text(StoreQuoteCopy.text("Items before fees and discounts only")).tag("itemsOnly")
            }
        }
    }
    private func entered(_ entry: SharedStoreQuoteDraft, commitments: [StoreQuotePage.Commitment], currency: Currency) throws -> EnteredStoreQuote {
        let draft = entry.store
        func cents(_ text: String) throws -> Int? { try DinnerEntry.money(text, currency: currency).map { Int($0.minorUnits) } }
        let minimum = try draft.orderMinimum(currency: currency)
        let wireMinimum = EnteredOrderMinimum(kind: .init(rawValue: minimum.kind.rawValue) ?? .unknown,
            minimumMinor: minimum.minimum.map { Int($0.minorUnits) }, eligibleSubtotalMinor: minimum.eligibleSubtotal.map { Int($0.minorUnits) })
        let supplies = try draft.reviewedSupply(commitments.map(\.id))?.map {
            EnteredCommitmentSupply(commitmentId: $0.id, unit: $0.unit.rawValue, requiredUnits: $0.requiredUnits,
                usableUnitsPerPackage: $0.usableUnitsPerPackage, packages: $0.packages)
        }
        let value = EnteredStoreQuote(label: draft.reviewedLabel, store: draft.storeID, branch: draft.branch, mode: draft.mode.rawValue,
            slot: ISO8601DateFormatter().string(from: draft.slot), observedAt: ISO8601DateFormatter().string(from: draft.observedAt), source: draft.source,
            currency: currency.rawValue, terms: draft.eligibilityTerms, itemsMinor: try cents(draft.itemSubtotal), checkoutMinor: try cents(draft.total), allChargesIncluded: draft.allChargesIncluded,
            available: draft.availability == 0 ? nil : draft.availability == 1, quantitiesMatched: draft.quantitiesMatched, singleStore: draft.singleStore,
            tripAlreadyPlanned: draft.alreadyPlanned, tripMinor: try cents(draft.tripCash), extraMinutes: try DinnerEntry.minutes(draft.extraMinutes),
            capMinor: try cents(entry.cap), capScope: entry.capScope, eligibilityConfirmed: entry.eligibilityReviewed,
            orderMinimum: wireMinimum, supplies: supplies)
        try value.validate(); return value
    }
    @ViewBuilder private func reviewFacts(_ review: StoreQuoteIntent, page: StoreQuotePage) -> some View {
        if let options = review.request.options {
            SharedStoreQuoteFacts(options: options, commitments: review.reviewedCommitments, shopID: page.shopId)
            Text(StoreQuoteCopy.text("Saving creates private proof only. It leaves the shared basket, prices, and store unchanged."))
                .font(.body.weight(.medium))
        } else if let pair = model.pairs.first(where: { $0.id == review.request.pairId }), let choice = review.request.choice {
            SharedStoreQuoteFacts(options: pair.options, commitments: pair.commitments, shopID: page.shopId)
            let option = pair.options[choice]
            LabeledContent(StoreQuoteCopy.text("Chosen store"), value: option.store + " · " + option.branch)
                .font(.headline)
            if let slot = serviceDate(option.slot) { Text(slot.formatted(date: .complete, time: .shortened)) }
            if review.action == .adoptions { Text(StoreQuoteCopy.text("Adopting revises the open shared draft and clears former store prices and checkout charges. It preserves the original quote proof and requires fresh checkout review.")) }
            else { Text(StoreQuoteCopy.text("Sending this proposal shares the comparison with the assigned shopper. It does not change the basket.")) }
        } else if let adult = page.adults.first(where: { $0.id == review.request.adultId }) {
            LabeledContent(StoreQuoteCopy.text("Named adult"), value: adult.label)
            Text(review.request.enabled == true ? StoreQuoteCopy.text("Grant budget access for this shop and current shopper assignment") : StoreQuoteCopy.text("Revoke this adult's budget access and pending quote proposals"))
        }
    }
    private func selectionLabel(_ option: EnteredStoreQuote, shopper: Bool) -> String {
        StoreQuoteCopy.format(shopper ? "Review adopting %@" : "Review proposing %@", option.branch)
    }
    private func actionLabel(_ intent: StoreQuoteIntent) -> String {
        let pair = model.pairs.first { $0.id == intent.request.pairId }
        let branch = intent.request.choice.flatMap { choice in pair?.options[choice].branch }
        switch intent.action {
        case .pairs: return StoreQuoteCopy.text("Save for me")
        case .proposals:
            return branch.map { StoreQuoteCopy.format("Propose %@ to the assigned shopper", $0) }
                ?? StoreQuoteCopy.text("Send reviewed store proposal")
        case .adoptions:
            return branch.map { StoreQuoteCopy.format("Use %@ for this draft", $0) }
                ?? StoreQuoteCopy.text("Adopt reviewed store for this draft")
        case .grants: return StoreQuoteCopy.text("Confirm named adult budget access")
        }
    }
}

private struct SharedStoreQuoteFacts: View {
    let options: EnteredStoreQuoteOptions
    let commitments: [StoreQuotePage.Commitment]
    let shopID: UUID
    var body: some View {
        if let result = try? SharedStoreQuoteMath.compare(options, commitments: commitments, shopID: shopID) {
            summary(options.first, result: result.first).accessibilityIdentifier("sharedQuotes.firstFacts")
            summary(options.second, result: result.second).accessibilityIdentifier("sharedQuotes.secondFacts")
            if let preferred = result.preferredByTotalCash, let delta = result.tripCashChange {
                let higher = preferred == SharedStoreQuoteMath.firstID ? options.second : options.first
                let difference = Money(minorUnits: abs(delta.minorUnits), currency: delta.currency)
                Text(StoreQuoteCopy.format("%@ costs %@ more with this trip.", higher.branch, dinnerMoney(difference)))
                    .font(.headline).foregroundStyle(Theme.action).monospacedDigit()
                    .accessibilityIdentifier("sharedQuotes.cashDelta")
            } else if let breakEven = result.firstTripCashBreakEven ?? result.secondTripCashBreakEven {
                let branch = result.firstTripCashBreakEven == nil ? options.second.branch : options.first.branch
                Text(StoreQuoteCopy.format("Extra travel of %@ for %@ breaks even.", dinnerMoney(breakEven), branch))
                    .font(.headline).monospacedDigit()
                    .accessibilityIdentifier("sharedQuotes.breakEven")
            } else if result.comparable && result.first.coverageConfirmed && result.second.coverageConfirmed && result.tripCashChange?.minorUnits == 0 {
                Text(StoreQuoteCopy.text("Both trips have the same confirmed total."))
            } else { Text(StoreQuoteCopy.text("The comparison is unresolved. Review both complete quotes.")) }
            DisclosureGroup(StoreQuoteCopy.text("Quote evidence and conditions")) {
                facts(options.first, result: result.first)
                facts(options.second, result: result.second)
                quoteMoneyChange("Items before fees and discounts, second minus first: %@", result.itemSubtotalChange)
                quoteMoneyChange("Checkout change, second minus first: %@", result.checkoutChange)
                if let minutes = result.extraMinutesChange { Text(dinnerFormat("Extra minutes change: %d", minutes)) }
            }
            ForEach(result.issues, id: \.self) { Text(dinnerIssue($0)) }
        } else { Text(StoreQuoteCopy.text("The comparison is unresolved. Review both complete quotes.")) }
    }
    private func summary(_ value: EnteredStoreQuote, result: StoreQuoteResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: value.store + " · " + value.branch).font(Theme.editorialFont(.title3))
            Text(verbatim: StoreQuoteCopy.fulfillmentWindow(value)).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(StoreQuoteCopy.format("Total with travel · %@", dinnerMoney(result.tripInclusive.total.exact)))
                .font(.headline).foregroundStyle(result.tripInclusive.total.exact == nil ? Theme.warning : Theme.ink)
            Text(dinnerFormat("Checkout: %@", dinnerMoney(result.checkout.total.exact)))
            if value.tripMinor == nil { Text(StoreQuoteCopy.text("Trip cost unknown")) }
            else { Text(dinnerFormat("Incremental trip cash: %@", householdMoney(value.tripMinor, currency: value.currency))) }
            if let minutes = value.extraMinutes { Text(dinnerFormat("Extra minutes: %d", minutes)) }
            else { Text(StoreQuoteCopy.text("Extra minutes unknown")) }
        }
        .fixedSize(horizontal: false, vertical: true).monospacedDigit()
        .accessibilityElement(children: .combine)
    }
    private func facts(_ value: EnteredStoreQuote, result: StoreQuoteResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: value.label).font(.headline)
            Text(dinnerFormat("Store and branch: %@ · %@", value.store, value.branch))
            Text(dinnerText(value.mode == "inStore" ? "In store" : value.mode == "delivery" ? "Delivery" : "Pickup"))
            if let date = serviceDate(value.slot) { Text(date.formatted(date: .complete, time: .shortened)) }
            LabeledContent(dinnerText("Evidence source"), value: value.source)
            if let date = serviceDate(value.observedAt) { LabeledContent(dinnerText("Observed at"), value: date.formatted(date: .complete, time: .shortened)) }
            if !value.terms.isEmpty { Text(dinnerFormat("Price conditions: %@", value.terms)) }
            Text(value.eligibilityConfirmed ? StoreQuoteCopy.text("Eligibility reviewed") : StoreQuoteCopy.text("Eligibility unresolved"))
            Text(dinnerFormat("Items before fees and discounts: %@", householdMoney(value.itemsMinor, currency: value.currency)))
            Text(value.tripAlreadyPlanned ? dinnerText("Trip already planned") : dinnerText("Additional trip"))
            Text(value.available == true ? dinnerText("Required availability reviewed") : dinnerText("Required availability unresolved"))
            let minimum = Currency(rawValue: value.currency).flatMap { value.orderMinimum?.reviewedMinimum(currency: $0) }
            QuoteOrderEvidenceSummary(status: result.minimumStatus, minimum: minimum,
                rows: value.supplies?.compactMap { try? $0.reviewedSupply() } ?? [],
                names: Dictionary(uniqueKeysWithValues: commitments.map { ($0.id, $0.label) }))
            cap(value)
        }.padding(.vertical, 6).accessibilityElement(children: .combine)
    }
    @ViewBuilder private func cap(_ value: EnteredStoreQuote) -> some View {
        if let cap = value.capMinor {
            Text(String(format: StoreQuoteCopy.text("Applicable cap: %@ · %@"), householdMoney(cap, currency: value.currency), StoreQuoteCopy.text(value.capScope == "itemsOnly" ? "Items before fees and discounts only" : "Whole checkout")))
            if let assessment = try? SharedStoreQuoteMath.capAssessment(value, commitmentsID: shopID) { Text(dinnerCap(assessment)) }
        } else { Text(dinnerText("No cap supplied")) }
    }
}
enum StoreQuoteCopy {
    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: args)
    }
    static func fulfillmentWindow(_ option: EnteredStoreQuote) -> String {
        let mode = dinnerText(option.mode == "inStore" ? "In store" : option.mode == "delivery" ? "Delivery" : "Pickup")
        let date = serviceDate(option.slot)?.formatted(date: .abbreviated, time: .shortened) ?? option.slot
        return mode + " · " + date
    }
    static func optionSummary(_ option: EnteredStoreQuote, tripTotal: Int?) -> String {
        let cost = tripTotal.map { format("Total with travel · %@", householdMoney($0, currency: option.currency)) }
            ?? text(option.tripMinor == nil ? "Trip cost unknown" : "Total with travel unknown")
        return [option.branch, fulfillmentWindow(option), cost].joined(separator: " · ")
    }
    static func text(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "StoreQuotes") }
}
