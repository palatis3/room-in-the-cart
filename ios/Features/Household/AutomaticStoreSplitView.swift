import SwiftUI
import CoreDomain
import HouseholdClient

struct AutomaticSplitLabel: View {
    var body: some View {
        let tool = HouseholdTool.stores
        HistoryRouteLabel(tool.title, detail: tool.summary, symbol: tool.symbol, tint: tool.area.tint)
    }
}

extension DinnerFeatureModel {
    func currentSplitDraft(_ pair: TwoStoreQuotePair) -> Bool {
        guard let shop, shop.id == pair.shopID, shop.revisionID == pair.baseRevisionID,
              shop.basisRevision == pair.basisRevision, phaseProvider(shop.id) == .draft,
              editable, budgetVisible, localIdeaWorkspaceID != nil else { return false }
        return true
    }
}

struct LocalAutomaticSplitSheet: View {
    @ObservedObject var model: DinnerFeatureModel
    let pair: TwoStoreQuotePair

    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    private struct Scope: Equatable {
        let account: MembershipSession
        let seat: SharedWeekSeat
        let workspaceGeneration: UUID
        let origin: DinnerFeatureModel.ChosenMealsOrigin
        let pair: TwoStoreQuotePair
        let currency: Currency
    }

    @State private var opened: Scope?
    @State private var needsCheck = false
    @State private var checkFailed = false
    @State private var attempt = 0

    private var scope: Scope? {
        guard model.paid, model.currentSplitDraft(pair), let origin = model.chosenMealsOrigin,
              let account = household.membershipSession, let seat = SharedWeekSeat(membership.model(for: account)),
              let currency = model.shop?.basis.currency else { return nil }
        return Scope(account: account, seat: seat, workspaceGeneration: access.generation, origin: origin,
                     pair: pair, currency: currency)
    }

    var body: some View {
        let covered = scene != .active || needsCheck
        ZStack {
            if let current = scope, opened == nil || opened == current {
                AutomaticSplitSheet(pair: pair, currency: current.currency, now: model.clock()) {
                    scene == .active && !needsCheck && scope == current
                }
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
            } else { SplitAccessEnded() }
            if covered {
                Theme.canvas.ignoresSafeArea()
                if scene == .active {
                    if checkFailed {
                        VStack {
                            Text(StoreQuoteCopy.text("Couldn’t verify planning access. Reconnect and try again."))
                            Button(StoreQuoteCopy.text("Check planning access")) { attempt += 1 }
                                .buttonStyle(PrimaryAction())
                            Button(ht("Close")) { dismiss() }.frame(minHeight: 44)
                        }.padding()
                    } else { ProgressView() }
                }
            }
        }
        .onAppear { if opened == nil { opened = scope } }
        .onChange(of: scene) { _, phase in
            if phase != .active { needsCheck = true; checkFailed = false }
        }
        .task(id: scene == .active && needsCheck ? attempt : nil) {
            guard scene == .active, needsCheck else { return }
            guard let opened, scope == opened, let member = membership.model(for: opened.account) else { dismiss(); return }
            checkFailed = false
            await member.verifyMembership()
            guard !Task.isCancelled else { return }
            guard scope == opened else { dismiss(); return }
            if member.verificationFailed { checkFailed = true }
            else { needsCheck = false }
        }
        .interactiveDismissDisabled(covered)
        .dinnerAccess(model, budget: true, keepsOrigin: true)
    }
}

struct SharedAutomaticSplitSheet: View {
    @ObservedObject var model: SharedStoreQuotesModel
    @ObservedObject var household: HouseholdModel
    let pair: StoreQuotePage.Pair
    @EnvironmentObject private var membership: MembershipCoordinator

    private var allowed: Bool {
        guard let page = model.page, model.live, model.review == nil, !model.hasPending,
              pair.current(in: page), model.pairs.contains(pair) else { return false }
        return membership.model(for: household.membershipSession)?.hasPaidAccess == true
    }

    var body: some View {
        if allowed, let page = model.page, let currency = Currency(rawValue: page.currency),
           let values = try? SharedStoreQuoteMath.pair(pair.options, commitments: pair.commitments, shopID: page.shopId) {
            AutomaticSplitSheet(pair: values, currency: currency, now: Date()) {
                guard allowed, await model.recheckSplit(pair) else { return false }
                return allowed
            }
        } else { SplitAccessEnded() }
    }
}

private struct SplitAccessEnded: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ContentUnavailableView(dinnerText("Planning access changed or expired. Reconnect and review again."), systemImage: "lock")
            .task { dismiss() }
    }
}

private struct AutomaticSplitSheet: View {
    let pair: TwoStoreQuotePair
    let currency: Currency
    let now: Date
    let authorize: @MainActor () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    var body: some View {
        NavigationStack {
            Group {
                switch Result(catching: { try AutomaticStoreSplit(pair: pair, currency: currency, at: now) }) {
                case .success(let split):
                    AutomaticSplitForm(pair: pair, split: split, authorize: authorize)
                case .failure(let error):
                    ContentUnavailableView(StoreQuoteCopy.text("Check the two quotes"), systemImage: "storefront",
                                           description: Text(splitMessage(error)))
                }
            }
            .navigationTitle(HouseholdTool.stores.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ht("Close")) { dismiss() } }
            }
        }
        .privacySensitive()
        .onChange(of: scene) { _, phase in if phase == .background { dismiss() } }
    }
}

private func splitMessage(_ error: Error) -> String {
    switch error as? AutomaticStoreSplit.Issue {
    case .sameStop: StoreQuoteCopy.text("To compare two stops, enter two different stores or branches.")
    case .packages:
        StoreQuoteCopy.text("Use at least two items. Turn on “Review packages by commitment” in both quotes. Check that each pack count covers the same quantity and unit.")
    case .minimum:
        StoreQuoteCopy.text("Check both order minimums. Each store must count all merchandise toward its minimum before discounts.")
    case .incompleteQuotes:
        StoreQuoteCopy.text("Review availability, offer terms and matching quantities at both stores. Include every checkout charge and enter the travel cost for each trip.")
    case .missingPrices: StoreQuoteCopy.text("Enter a price for each pack at both stores.")
    case .unconfirmed: StoreQuoteCopy.text("Review how these offers apply to smaller baskets.")
    case .itemsMismatch(let store): StoreQuoteCopy.format("Pack prices don’t add up to the item subtotal at %@.", store)
    case .chargesMismatch(let store): StoreQuoteCopy.format("Prices, fees and discounts must add up to the full checkout at %@.", store)
    case .noSplit: StoreQuoteCopy.text("No two-stop split meets both minimums and your store choices. Review any items you fixed to one store.")
    case .searchLimit: StoreQuoteCopy.text("Too many combinations to verify. Choose a store for a few items and try again.")
    case .invalidAmount, nil: StoreQuoteCopy.text("Check the amounts. Enter zero for a confirmed free item or charge. Use up to two decimal places.")
    }
}

private struct SplitEntry: Equatable, Sendable {
    var prices: [UUID: String] = [:]
    var charges = ""
    var hasCoupon = false, hasWaiver = false
    var coupon = "", couponMinimum = "", fee = "", waiverMinimum = ""

    func terms(currency: Currency) throws -> AutomaticStoreSplit.Terms {
        func amount(_ text: String) throws -> Money {
            guard let value = try DinnerEntry.money(text, currency: currency) else { throw AutomaticStoreSplit.Issue.invalidAmount }
            return value
        }
        let prices = try prices.mapValues { value -> Money in
            guard let price = try DinnerEntry.money(value, currency: currency) else { throw AutomaticStoreSplit.Issue.missingPrices }
            return price
        }
        return try .init(packPrices: prices, fixedCharges: amount(charges),
                         coupon: hasCoupon ? .init(amount: amount(coupon), threshold: amount(couponMinimum)) : nil,
                         feeWaiver: hasWaiver ? .init(amount: amount(fee), threshold: amount(waiverMinimum)) : nil)
    }
}

private struct SplitDraft: Equatable, Sendable {
    var extra = "", goal = ""
    var first = SplitEntry(), second = SplitEntry()
    var pins: [UUID: AutomaticStoreSplit.Stop] = [:]

    // Run the bounded search away from the main actor. No household state leaves the device.
    func estimate(_ split: AutomaticStoreSplit, confirmed: Bool) async throws -> AutomaticStoreSplit.Estimate {
        let currency = split.before.currency
        guard let extra = try DinnerEntry.money(extra, currency: currency),
              let goal = try DinnerEntry.money(goal, currency: currency) else { throw AutomaticStoreSplit.Issue.invalidAmount }
        return try split.estimate(first: first.terms(currency: currency), second: second.terms(currency: currency),
                                  extraStop: extra, goal: goal, pinned: pins, conditionsReviewed: confirmed)
    }
}

private struct AutomaticSplitForm: View {
    let pair: TwoStoreQuotePair
    let split: AutomaticStoreSplit
    let authorize: @MainActor () async -> Bool
    @State private var draft = SplitDraft()
    @State private var confirmed = false
    @State private var finding = false
    @State private var result: AutomaticStoreSplit.Estimate?
    @State private var issue: String?
    @FocusState private var focus: String?
    @AccessibilityFocusState private var messageFocus: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var currency: Currency { split.before.currency }
    private var base: StoreQuoteOption { split.baseline == .first ? pair.first : pair.second }
    private var other: StoreQuoteOption { split.baseline == .first ? pair.second : pair.first }
    private func label(_ option: StoreQuoteOption) -> String {
        if pair.first.label != pair.second.label { return option.label }
        return option.quote.context.storeID + " · " + option.quote.context.branchID
    }

    var body: some View {
        WorkingForm {
            if let result { review(result) }
            else { editor }
        }
        .id(result != nil)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: focus != nil, title: ledgerText("Done")) { focus = nil }
        .disabled(finding)
        .onChange(of: draft) { _, _ in confirmed = false; issue = nil }
        .task(id: finding) {
            guard finding else { return }
            defer { finding = false }
            do {
                let estimate = try await draft.estimate(split, confirmed: confirmed)
                guard !Task.isCancelled else { return }
                // Re-read the matching pair and grant before showing a shared result.
                guard await authorize() else {
                    issue = StoreQuoteCopy.text("The quotes or shopping list changed. Refresh access and open a current comparison.")
                    return
                }
                guard !Task.isCancelled else { return }
                result = estimate
            } catch {
                guard !Task.isCancelled else { return }
                issue = splitMessage(error)
                messageFocus = true
            }
        }
    }

    @ViewBuilder private var editor: some View {
        Section {
            DinnerBanner(StoreQuoteCopy.format("One stop at %@ costs %@", label(base), dinnerMoney(split.before)),
                         detail: StoreQuoteCopy.text("This is the lower full-trip total. Add only what it would cost to visit the other store too."),
                         pose: .math)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Label(StoreQuoteCopy.text("Have both quotes ready. Switching apps or locking this iPhone clears the prices you enter here."), systemImage: "lock")
                .font(.footnote).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            amount(StoreQuoteCopy.text("Minimum savings to make it worth it"), $draft.goal, "goal")
            amount(StoreQuoteCopy.text("Cost of the extra stop"), $draft.extra, "extra")
        }
        storeTerms(pair.first, entry: $draft.first, key: "first")
        storeTerms(pair.second, entry: $draft.second, key: "second")
        Section {
            ForEach(split.items) { item in
                itemPrices(item)
            }
        } header: {
            DinnerSectionTitle(StoreQuoteCopy.text("Price per pack before store coupons"), symbol: "tag")
        } footer: {
            Text(StoreQuoteCopy.text("Store choices apply only to the two-stop estimate. The one-stop price covers the whole list at one store."))
        }
        Section {
            Toggle(StoreQuoteCopy.text("I checked that pack prices and fixed charges still apply to smaller baskets. All items count toward the thresholds before discounts."), isOn: $confirmed)
                .accessibilityIdentifier("automaticSplit.confirm")
            if let issue {
                Text(verbatim: issue).foregroundStyle(Theme.warning).accessibilityFocused($messageFocus)
                    .accessibilityIdentifier("automaticSplit.issue")
            }
            if finding { ProgressView() }
            Button(StoreQuoteCopy.text("Find a split")) {
                focus = nil
                issue = nil
                finding = true
            }
            .buttonStyle(PrimaryAction()).disabled(!confirmed)
            .accessibilityIdentifier("automaticSplit.find")
        } footer: {
            Text(StoreQuoteCopy.text("This estimate stays on this screen. It does not propose a store or change the shared list."))
        }
    }

    private func amount(_ title: String, _ binding: Binding<String>, _ key: String) -> some View {
        EnteredQuoteValueField(title: title + " · " + currency.rawValue, value: binding,
                               identifier: "automaticSplit." + key, focus: $focus)
            .keyboardType(.decimalPad)
    }

    private func storeTerms(_ option: StoreQuoteOption, entry: Binding<SplitEntry>, key: String) -> some View {
        Section {
            let source = option.quote.context
            Text(verbatim: [source.storeID, source.branchID, source.source,
                            source.observedAt.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · "))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if let terms = option.eligibilityTerms { Text(verbatim: terms).font(.callout) }
            if let subtotal = try? TwoStoreQuoteEngine.itemSubtotal(option) {
                DinnerAmountRow(StoreQuoteCopy.text("Items before fees and discounts only"), value: dinnerMoney(subtotal))
            }
            if let minimum = option.orderMinimum?.minimum {
                DinnerAmountRow(dinnerText("Required merchandise subtotal"), value: dinnerMoney(minimum))
            }
            if let total = try? CheckoutEngine.evaluate(option.quote).total.exact {
                DinnerAmountRow(StoreQuoteCopy.text("Full checkout"), value: dinnerMoney(total))
            }
            amount(StoreQuoteCopy.text("Fixed fees, taxes and deposits"), entry.charges, key + ".charges")
            Toggle(StoreQuoteCopy.text("Coupon for the basket"), isOn: entry.hasCoupon)
            if entry.wrappedValue.hasCoupon {
                amount(StoreQuoteCopy.text("Amount off"), entry.coupon, key + ".coupon")
                amount(StoreQuoteCopy.text("Spend needed for the coupon"), entry.couponMinimum, key + ".couponMinimum")
            }
            Toggle(StoreQuoteCopy.text("Fee waived above a minimum"), isOn: entry.hasWaiver)
            if entry.wrappedValue.hasWaiver {
                amount(StoreQuoteCopy.text("Extra fee below the minimum"), entry.fee, key + ".fee")
                amount(StoreQuoteCopy.text("Spend needed to waive the fee"), entry.waiverMinimum, key + ".waiverMinimum")
            }
        } header: {
            DinnerSectionTitle(label(option), symbol: "storefront")
        } footer: {
            Text(StoreQuoteCopy.text("Enter zero if there are no fixed charges. Keep a fee that can be waived separate."))
        }
    }

    private func itemPrices(_ item: AutomaticStoreSplit.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: item.name).font(.headline).accessibilityAddTraits(.isHeader)
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            layout {
                pack(item.first, option: pair.first, entry: $draft.first, key: "first")
                pack(item.second, option: pair.second, entry: $draft.second, key: "second")
            }
            Picker(StoreQuoteCopy.text("Store if you split"), selection: $draft.pins[item.id]) {
                Text(StoreQuoteCopy.text("Automatic")).tag(AutomaticStoreSplit.Stop?.none)
                Text(verbatim: label(pair.first)).tag(Optional(AutomaticStoreSplit.Stop.first))
                Text(verbatim: label(pair.second)).tag(Optional(AutomaticStoreSplit.Stop.second))
            }
            .pickerStyle(.menu)
            .accessibilityLabel(StoreQuoteCopy.format("Store for %@ if you split the list", item.name))
        }
        .padding(.vertical, 6)
    }

    private func pack(_ supply: StoreCommitmentSupply, option: StoreQuoteOption,
                      entry: Binding<SplitEntry>, key: String) -> some View {
        let text = Binding(get: { entry.wrappedValue.prices[supply.id] ?? "" },
                           set: { entry.wrappedValue.prices[supply.id] = $0 })
        return VStack(alignment: .leading, spacing: 3) {
            amount(label(option), text, key + "." + supply.id.uuidString)
            Text(verbatim: packSummary(supply)).font(.footnote).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func packSummary(_ supply: StoreCommitmentSupply) -> String {
        dinnerFormat("%lld packs × %lld %@ · %lld left", supply.packages, supply.usableUnitsPerPackage,
                     dinnerUnit(supply.unit), (try? supply.surplus()) ?? 0)
    }

    @ViewBuilder private func review(_ estimate: AutomaticStoreSplit.Estimate) -> some View {
        Section {
            let belowGoal = estimate.savings.minorUnits > 0
                ? StoreQuoteCopy.text("The split falls short of your goal")
                : StoreQuoteCopy.text("No savings from a second stop")
            DinnerBanner(estimate.worthwhile ? StoreQuoteCopy.text("The extra stop meets your goal") : belowGoal,
                         detail: difference(estimate.savings), pose: estimate.worthwhile ? .checked : .math)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                .accessibilityElement(children: .combine).accessibilityFocused($messageFocus)
                .accessibilityIdentifier("automaticSplit.decision")
                .task { messageFocus = true }
            DinnerAmountRow(StoreQuoteCopy.format("One stop at %@", label(base)), value: dinnerMoney(split.before))
                .listRowBackground(estimate.worthwhile ? Theme.surface : DinnerTint.sage)
            DinnerAmountRow(StoreQuoteCopy.text(estimate.worthwhile ? "Two stops with travel" : "Two stops would cost"),
                            value: dinnerMoney(estimate.after))
                .listRowBackground(estimate.worthwhile ? DinnerTint.sage : Theme.surface)
            if !draft.pins.isEmpty {
                Text(StoreQuoteCopy.text("Store choices apply only to the two-stop estimate. The one-stop price covers the whole list at one store."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            DinnerAmountRow(StoreQuoteCopy.text("Minimum savings"), value: dinnerMoney(try? DinnerEntry.money(draft.goal, currency: currency)))
            Button(StoreQuoteCopy.text("Adjust prices or store choices")) { messageFocus = false; result = nil }
                .frame(minHeight: 44).accessibilityIdentifier("automaticSplit.adjust")
        } footer: {
            Text(StoreQuoteCopy.text("Estimated from the prices you entered. Your list and orders stay unchanged."))
        }
        stopDetails(other, estimate: estimate, moving: true)
        stopDetails(base, estimate: estimate, moving: false)
        Section {
            DinnerAmountRow(StoreQuoteCopy.format("Travel for %@", label(base)), value: dinnerMoney(split.baseTravel))
            DinnerAmountRow(StoreQuoteCopy.text("Cost of the extra stop"), value: dinnerMoney(estimate.extraStop))
        } header: {
            DinnerSectionTitle(dinnerText("Travel cost and time"), symbol: "car")
        } footer: {
            Text(StoreQuoteCopy.text("Travel is included once. Time has no cash value in this estimate."))
        }
    }

    private func difference(_ savings: Money) -> String {
        if savings.minorUnits == 0 { return StoreQuoteCopy.text("The two trips cost the same after travel.") }
        let amount = Money(minorUnits: abs(savings.minorUnits), currency: savings.currency)
        return StoreQuoteCopy.format(savings.minorUnits > 0 ? "Two stops cost %@ less after travel." : "Two stops cost %@ more after travel.", dinnerMoney(amount))
    }

    private func stopDetails(_ option: StoreQuoteOption, estimate: AutomaticStoreSplit.Estimate, moving: Bool) -> some View {
        let checkout = option.id == pair.first.id ? estimate.first : estimate.second
        let heading = estimate.worthwhile
            ? StoreQuoteCopy.format(moving ? "Move to %@" : "Keep at %@", label(option))
            : StoreQuoteCopy.format("%@ if you split the list", label(option))
        return Section {
            ForEach(split.items.filter { estimate.moved.contains($0.id) == moving }) { item in
                let supply = option.id == pair.first.id ? item.first : item.second
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.name).font(.headline)
                    Text(verbatim: packSummary(supply)).font(.subheadline).foregroundStyle(Theme.secondary)
                    if draft.pins[item.id] != nil {
                        Label(StoreQuoteCopy.text("Your store choice"), systemImage: "lock").font(.footnote)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier((moving ? "automaticSplit.move." : "automaticSplit.keep.") + item.id.uuidString)
            }
            DinnerAmountRow(StoreQuoteCopy.text("Items before fees and discounts only"), value: dinnerMoney(checkout.items))
            if let minimum = option.orderMinimum?.minimum {
                DinnerAmountRow(dinnerText("Required merchandise subtotal"), value: dinnerMoney(minimum))
            }
            DinnerAmountRow(StoreQuoteCopy.text("Fees, taxes and deposits"), value: dinnerMoney(checkout.charges))
            DinnerAmountRow(StoreQuoteCopy.text("Coupon applied"), value: dinnerMoney(checkout.discount))
            DinnerAmountRow(StoreQuoteCopy.text("Checkout"), value: dinnerMoney(checkout.total))
                .listRowBackground(estimate.worthwhile ? DinnerTint.sage : Theme.surface)
        } header: {
            DinnerSectionTitle(heading, symbol: estimate.worthwhile && moving ? "arrow.right.circle" : "basket")
        }
    }
}
