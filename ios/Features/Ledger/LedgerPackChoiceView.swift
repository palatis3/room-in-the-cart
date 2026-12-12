import SwiftUI
import CoreDomain

struct LedgerPackChoiceView: View {
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    let shopID: UUID
    let lineID: UUID
    @State private var draft = ComparisonDraft()
    @State private var source = ""
    @State private var observedAt = Date()
    @State private var review: LedgerPackReview?
    @State private var savedOfferID: String?
    @State private var validation: String?
    @State private var initialized = false
    @State private var compareSecond = false
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    private struct Ingredient: Equatable {
        let shopID: UUID
        let lineID: UUID
        let name: String
        let unit: UnitOfMeasure
    }
    private enum Field { case firstLabel, firstAmount, firstPrice, secondLabel, secondAmount, secondPrice, source, cap }
    @FocusState private var field: Field?

    private var currentRequirement: LedgerPackRequirement? {
        guard let shop = model.workspace.shops.first(where: { $0.id == shopID }) else { return nil }
        return try? LedgerPackRequirement.review(shop: shop, lineID: lineID, bindings: model.workspace.dinnerPlanning.portionBindings)
    }
    var body: some View {
        let requirement = currentRequirement
        let ingredient = requirement.map { Ingredient(shopID: shopID, lineID: lineID, name: $0.name, unit: $0.quantity.unit) }
        WorkingForm {
            if let review {
                if let savedOfferID {
                    savedChoice(review, offerID: savedOfferID)
                } else {
                    reviewPacks(review)
                }
            } else {
                if let requirement {
                    let stock = liveStock
                    Section(ledgerText("Current ingredient need")) {
                        ingredientSummary(requirement, stock: stock)
                        Text(ledgerText(stock == nil
                            ? "Only confirmed food matched to this list and its current pickup allocation can reduce the purchase."
                            : "Food reserved for other needs is excluded. This choice must be reviewed again if the batch or pickup changes."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }
                if fullyCovered {
                    Section {
                        Text(ledgerText("Use confirmed food at home · no purchase needed")).font(.headline)
                        Button(ledgerText("Review use-at-home plan"), action: prepareAtHome)
                            .buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerReviewAtHome")
                    }
                } else {
                    packEntry(requirement)
                }
            }
            if let validation {
                Label(validation, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            LedgerSaveStatus(model: model)
        }
        // Start each step at its heading even when the prior form was scrolled to its last row.
        .id(savedOfferID != nil ? "saved" : review == nil ? "entry" : "review")
        .workingSurface().scrollDismissesKeyboard(.interactively)
            .navigationTitle(ledgerText("Choose whole packs"))
            .disabled(model.saving || !model.ready)
            .toolbar {
                if savedOfferID == nil {
                    ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) }
                }
            }
            .keyboardDoneAction(visible: field != nil, title: ledgerText("Done"), identifier: "ledger.pack.keyboardDone") { field = nil }
            .onChange(of: field) { if field != nil { validation = nil } }
            .task {
                await pickup.load()
                if pickup.pantryIsActive { _ = await pickup.refreshPantryStock() }
            }
            .onChange(of: ingredient, initial: true) { previous, current in
                guard let current else { draft.aConversion = nil; draft.bConversion = nil; return }
                if !initialized || previous?.shopID != current.shopID || previous?.lineID != current.lineID {
                    draft = ComparisonDraft(currency: model.workspace.shops.first(where: { $0.id == current.shopID })?.basis.currency ?? .groceryDefault())
                    draft.aUnit = current.unit
                    draft.bUnit = current.unit
                    initialized = true
                    compareSecond = false
                }
                draft.item = current.name
                draft.unit = current.unit
            }
    }

    private func ingredientSummary(_ requirement: LedgerPackRequirement, stock: Quantity?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: requirement.name).marketJournalTitle(.title2)
            LabeledContent(ledgerText("Needed for this list"), value: ledgerQuantity(requirement.quantity))
                .font(.headline)
            LabeledContent(ledgerText("Protected inside that amount"), value: ledgerQuantity(requirement.protectedQuantity))
                .accessibilityElement(children: .combine)
            if let stock {
                Divider()
                LabeledContent(ledgerText("Confirmed food allocated to this need"), value: ledgerQuantity(stock))
            }
        }
        .font(.subheadline).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .shopPaper()
        .listRowInsets(EdgeInsets())
    }

    @ViewBuilder private func packEntry(_ requirement: LedgerPackRequirement?) -> some View {
        packFields(.a, requirement: requirement)
        Section {
            Toggle(ledgerText("Compare another pack"), isOn: $compareSecond)
                .accessibilityIdentifier("ledgerCompareAnotherPack")
        }
        if compareSecond {
            packFields(.b, requirement: requirement)
        }
        Section(ledgerText("Reviewed price evidence")) {
            packField(ledgerText("Where you checked these packs and prices"), text: $source, focus: .source)
            DatePicker(ledgerText("Checked at"), selection: $observedAt)
            packField(ledgerFormat("Item-only spending limit (%@, optional)", draft.currency.rawValue),
                      text: $draft.cap, focus: .cap, keyboard: .decimalPad)
            Text(ledgerText("Blank amount or price stays unresolved. A resolved pack can be selected even when the other pack is unknown."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            Button(ledgerText("Review whole packs"), action: prepare)
                .buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerReviewPacks")
        }
        Section {
            NavigationLink {
                WholePackTripExample(currency: draft.currency)
            } label: {
                ShopActionLabel(dinnerText("First shop with a whole bottle"),
                                detail: dinnerText("Fictional sample prices"), systemImage: "function")
            }
        }
    }

    private func packFields(_ pack: ComparisonPack, requirement: LedgerPackRequirement?) -> some View {
        let first = pack == .a
        let title = ledgerText(first ? "First pack" : "Second pack")
        let name = first ? $draft.aLabel : $draft.bLabel
        let unit = first ? $draft.aUnit : $draft.bUnit
        return Section {
            packField(ledgerText(first ? "First pack label" : "Second pack label"),
                      text: name, focus: first ? .firstLabel : .secondLabel)
            packField(ledgerText(first ? "First pack usable amount" : "Second pack usable amount"),
                      text: first ? $draft.aQuantity : $draft.bQuantity, focus: first ? .firstAmount : .secondAmount,
                      keyboard: .numbersAndPunctuation)
            Picker(ledgerText("Unit"), selection: unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if let requirement {
                PackConversionControl(packLabel: name.wrappedValue.isEmpty ? title : name.wrappedValue,
                                      sourceUnit: unit.wrappedValue, targetUnit: requirement.quantity.unit,
                                      conversion: first ? $draft.aConversion : $draft.bConversion,
                                      identifier: "ledgerPackConversion-" + pack.rawValue)
            }
            packField(ledgerFormat(first ? "First pack price, %@" : "Second pack price, %@", draft.currency.rawValue),
                      text: first ? $draft.aPrice : $draft.bPrice, focus: first ? .firstPrice : .secondPrice, keyboard: .decimalPad)
        } header: {
            PackJournalHeading(title)
        }
    }

    private func packField(_ title: String, text: Binding<String>, focus: Field, keyboard: UIKeyboardType = .default) -> some View {
        WorkingField(title, onTitleTap: { field = focus }) {
            TextField(title, text: text, prompt: Text(verbatim: ""))
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(keyboard)
                .focused($field, equals: focus)
                .accessibilityIdentifier(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { field = focus })
    }

    @ViewBuilder private func reviewPacks(_ review: LedgerPackReview) -> some View {
        let rates = ComparisonShelfRates(inputs: review.request, result: review.result,
                                         currency: review.sourceShop.basis.currency, locale: locale)
        Section(ledgerText("Review whole packs for this item")) {
            ingredientSummary(review.requirement, stock: review.request.confirmedAtHome)
            if review.request.confirmedAtHome != nil {
                if let remaining = review.result.offerA.amountToBuy, let unit = review.result.unit {
                    LabeledContent(ledgerText("Needed after confirmed stock"),
                                   value: ledgerQuantity(Quantity(amount: remaining, unit: unit, originalLiteral: remaining.description)))
                        .font(.headline).monospacedDigit()
                }
                Text(ledgerText("Food reserved for other needs is excluded. This choice must be reviewed again if the batch or pickup changes."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            if let preferred = review.result.preferredOfferID,
               let offer = [review.request.offerA, review.request.offerB].compactMap({ $0 }).first(where: { $0.id == preferred }),
               let cost = (preferred == review.request.offerA.id ? review.result.offerA : review.result.offerB)?.totalCost {
                LabeledContent(ledgerFormat("Lower item total: %@", review.request.verdictName(for: offer)),
                               value: moneyText(cost, locale: locale))
                    .font(.headline).monospacedDigit()
            } else if let summary = review.result.purchaseSummary, review.result.offerA.packsToBuy != 0 {
                Text(summary).font(.headline)
            }
            if let verdict = rates.verdict {
                Label(verdict, systemImage: "ruler")
                    .font(.subheadline.weight(.medium)).monospacedDigit()
            }
            if let limit = review.request.itemCap {
                Text(message("Item spending limit: %@", moneyText(limit, locale: locale))).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(ledgerText("Item-only comparison. Whole-checkout affordability still needs all groceries, fees and other charges."))
                Text("\(review.source) · \(review.reviewedAt.formatted())")
            }
            .font(.footnote).foregroundStyle(Theme.secondary)
        }
        if review.result.offerA.packsToBuy == 0 {
            Section {
                Text(ledgerText("Use confirmed food at home · no purchase needed")).font(.headline)
                Text(ledgerText("Keep every meal and protected portion. This decision adds no purchased item or item charge."))
                firstTripSubtotal(review, option: review.result.offerA)
                Button(ledgerText("Use confirmed food for this need")) { save(review, offerID: review.request.offerA.id) }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerUseAtHome")
            }
        } else {
            result(review.result.offerA, offer: review.request.offerA, rate: rates.first, review: review)
            if let other = review.result.offerB, let offer = review.request.offerB {
                result(other, offer: offer, rate: rates.second, review: review)
            }
        }
        Button {
            self.review = nil
            validation = nil
        } label: {
            ShopActionLabel(ledgerText("Keep editing"), systemImage: "pencil")
        }
        .accessibilityLabel(ledgerText("Keep editing"))
    }

    private func savedChoice(_ review: LedgerPackReview, offerID: String) -> some View {
        let atHome = review.result.offerA.packsToBuy == 0
        let first = offerID == review.request.offerA.id
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: review.requirement.name).marketJournalTitle(.title2)
                Label(ledgerText(atHome ? "Use-at-home choice saved for review." : "Pack choice saved for checkout review."),
                      systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Theme.action)
                if !atHome, let offer = first ? review.request.offerA : review.request.offerB,
                   let result = first ? review.result.offerA : review.result.offerB,
                   let count = result.packsToBuy, let price = offer.price {
                    Divider()
                    Text(verbatim: review.request.verdictName(for: offer)).font(.headline)
                    WholePackCalculation(count: count, price: price, total: result.totalCost)
                    if let leftover = result.leftoverText(in: review.requirement.quantity.unit) {
                        Text(leftover).font(.subheadline).monospacedDigit()
                    }
                }
            }
            .shopPaper()
            .listRowInsets(EdgeInsets())
            Text(ledgerText(atHome
                ? "Your ingredient needs are unchanged. Open Review checkout to save the use-at-home plan. This does not place a retailer order."
                : "Your ingredient needs are unchanged. Open Review checkout to apply the purchased amount and item cost. An earlier saved checkout keeps its existing terms until you review it."))
            Button(ledgerText("Done")) { dismiss() }.buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerPackDone")
        }
    }

    private func result(_ result: OfferResult, offer: PackOffer, rate: String?, review: LedgerPackReview) -> some View {
        let name = review.request.verdictName(for: offer)
        return Section {
            if let cost = result.totalCost {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ledgerText("Item cost")).font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(moneyText(cost, locale: locale)).font(.title.bold()).monospacedDigit()
                    if let count = result.packsToBuy, count > 0, let price = offer.price {
                        WholePackCalculation(count: count, price: price)
                    }
                    if let limit = result.itemLimitText {
                        Text(limit).font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle((result.itemHeadroom?.minorUnits ?? 0) < 0 ? Theme.warning : Theme.ink)
                    }
                }
                .padding(.vertical, 4)
            } else {
                LabeledContent(ledgerText("Item cost"), value: tr("Cost unresolved"))
                    .foregroundStyle(Theme.warning)
                if let price = offer.price {
                    LabeledContent(groceryCurrencyLabel("Price for one pack (%@)", price.currency), value: moneyText(price, locale: locale))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ledgerPackEnteredPrice-\(offer.id)")
                }
            }
            if let count = result.packsToBuy {
                LabeledContent(ledgerText("Whole packs to buy"), value: String(count))
                    .font(.headline).monospacedDigit()
                    .accessibilityElement(children: .combine).accessibilityIdentifier("ledgerPackCount-\(offer.id)")
            }
            VStack(alignment: .leading, spacing: 8) {
                if let usable = offer.usableQuantity {
                    LabeledContent(tr("Usable amount in one pack"), value: ledgerQuantity(usable))
                }
                if let purchased = result.purchasedAmount, let unit = review.result.unit {
                    LabeledContent(ledgerText("Purchased usable amount"), value: ledgerQuantity(Quantity(amount: purchased, unit: unit, originalLiteral: purchased.description)))
                }
                if let leftover = result.leftover, let unit = review.result.unit {
                    LabeledContent(ledgerText("Left after this need"), value: ledgerQuantity(Quantity(amount: leftover, unit: unit, originalLiteral: leftover.description)))
                        .fontWeight(.semibold)
                }
                if let basis = offer.confirmedConversion {
                    Text(ComparisonConversion.readableText(for: basis))
                        .accessibilityIdentifier("ledgerPackBasis-\(offer.id)")
                }
                if let rate {
                    LabeledContent(ledgerText("Unit price"), value: rate)
                }
                LabeledContent(ledgerText("Currency"), value: review.sourceShop.basis.currency.rawValue)
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .font(.subheadline).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            ForEach(result.issues, id: \.self) { issue in
                Text(issue.explanation).foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("ledgerPackIssue-\(offer.id)-\(issue.rawValue)")
            }
            if result.isResolved, result.packsToBuy.map({ $0 > 0 }) == true {
                firstTripSubtotal(review, option: result)
                Button(ledgerFormat("Choose %@ for checkout review", name)) { save(review, offerID: offer.id) }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerChoosePack-\(offer.id)")
            }
        } header: {
            PackJournalHeading(name)
        }
    }

    @ViewBuilder private func firstTripSubtotal(_ review: LedgerPackReview, option: OfferResult) -> some View {
        if model.revision == review.workspaceRevision, model.sourceWorkspaceID == review.sourceWorkspaceID,
           review.request.confirmedAtHome == liveStock,
           let others = try? GroceryCostReview.unchangedLines(in: review.sourceShop, excluding: [review.lineID], at: Date()),
           let basket = try? GroceryCostReview(lines: others + [(review.lineID, option.totalCost)],
                                                currency: review.sourceShop.basis.currency, inventoryComplete: true) {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(dinnerText("Known grocery subtotal"), value: dinnerMoney(basket.known))
                    .font(.headline)
                if basket.unpriced.isEmpty {
                    LabeledContent(dinnerText("Unpriced groceries"), value: String(basket.unpriced.count))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Text(dinnerText("The basket includes the full packs you would buy today. Only confirmed usable stock reduces a later purchase. Taxes and fees are separate."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            if !basket.unpriced.isEmpty {
                let label = dinnerPlanFormat("Unpriced groceries: %lld. The total is uncertain.", Int64(basket.unpriced.count))
                DisclosureGroup {
                    ForEach(review.sourceShop.lines.filter { basket.unpriced.contains($0.id) }) { line in
                        Text(verbatim: line.name)
                    }
                } label: {
                    Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: label, identifier: "ledgerPackMissingPrices-" + option.offerID))
            }
        }
    }
    private var liveStock: Quantity? {
        guard let shop = model.workspace.shops.first(where: { $0.id == shopID }) else { return nil }
        return try? pickup.confirmedPackStock(shop: shop, lineID: lineID, bindings: model.workspace.dinnerPlanning.portionBindings)
    }
    private var fullyCovered: Bool {
        guard let stock = liveStock, let shop = model.workspace.shops.first(where: { $0.id == shopID }),
              let quantity = try? shop.quantity(forLineID: lineID) else { return false }
        return stock.amount >= quantity.amount
    }
    private func save(_ review: LedgerPackReview, offerID: String) {
        Task {
            do {
                if try await review.save(offerID: offerID, ledger: model, pickup: pickup) {
                    savedOfferID = offerID
                }
                validation = nil
            }
            catch { validation = ledgerText("The list or reviewed source changed. Make a new pack review before choosing.") }
        }
    }
    private func prepareAtHome() {
        do {
            review = try LedgerPackReview.prepare(ledger: model, shopID: shopID, lineID: lineID,
                offerA: PackOffer(id: "a", label: ledgerText("Confirmed food at home"), usableQuantity: nil, price: nil),
                offerB: nil,
                itemCap: nil, at: Date(), source: ledgerText("Reviewed pantry or freezer allocation"), pickup: pickup)
            guard review?.result.offerA.packsToBuy == 0 else { review = nil; throw LedgerPackError.staleSource }
            validation = nil
        } catch { validation = ledgerText("The list or confirmed stock changed. Review the current checkout copy and allocation, then review packs again.") }
    }
    private func prepare() {
        do {
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !draft.aLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (!compareSecond || !draft.bLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else { throw LedgerPackError.invalidEvidence }
            guard let requirement = currentRequirement,
                  draft.item == requirement.name, draft.unit == requirement.quantity.unit else { throw LedgerPackError.staleSource }
            let offers = try ComparisonModel(draft: draft).request(includeSecondOffer: compareSecond)
            review = try LedgerPackReview.prepare(ledger: model, shopID: shopID, lineID: lineID,
                offerA: offers.offerA, offerB: offers.offerB, itemCap: offers.itemCap, at: observedAt, source: source, pickup: pickup)
            field = nil
            validation = nil
        } catch LedgerPackError.staleSource { validation = ledgerText("The list or confirmed stock changed. Review the current checkout copy and allocation, then review packs again.") }
        catch DinnerPlanningError.reviewRequired { validation = dinnerText("Review the current ingredient portions") }
        catch { validation = ledgerText("Enter the pack labels, checked source and valid amounts. Unknown amounts stay blank.") }
    }
}

/// A stock-only plan has meal commitments, but no retailer basket to place.
struct LedgerAtHomePlanView: View {
    @ObservedObject var model: PickupModel
    @Environment(\.pickupLedger) private var ledger
    var reviewNotice: String? {
        let allocation = model.allocation
        if allocation?.confirmedCoverageComplete == true {
            return model.hasCurrentBasketStockBasis ? nil : ledgerText("Current quantities still cover the meal needs. Review the updated stock before relying on this plan.")
        }
        if allocation?.demands.contains(where: { $0.issues.isEmpty && ($0.shortfall ?? .zero) > .zero }) == true {
            return ledgerText("Confirmed food no longer covers every need. Review the current allocation and purchase needs again.")
        }
        return ledgerText("Stock coverage is uncertain. Review the available amounts for these meals.")
    }

    var body: some View {
        let notice = reviewNotice
        JournalList {
            PickupSaveStatus(model: model)
            Section {
                Text(ledgerText(notice == nil
                    ? "Use confirmed food at home · no purchase needed" : "Review ingredient and purchase needs")).font(.headline)
                Text(ledgerText("No retailer order was created. Meal needs and protected portions stay recorded."))
                if let notice {
                    Text(notice)
                        .foregroundStyle(Theme.warning)
                }
            }
            if let journey = model.journey {
                Section(ledgerText("Meal needs kept in this plan")) {
                    ForEach(journey.plannedNeeds) { need in
                        Text("\(need.name): \(ledgerQuantity(need.amount))")
                        if let coverage = model.allocation?.demands.first(where: { $0.id == need.id }), let allocated = coverage.allocated {
                            Text(ledgerFormat("Confirmed at home for this need: %@", ledgerQuantity(Quantity(amount: allocated, unit: coverage.unit, originalLiteral: allocated.description))))
                        }
                    }
                }
                NavigationLink(pTr("Confirm pantry or freezer food")) {
                    WorkingForm { PickupSavedStockSection(model: model, journey: journey) }
                        .navigationTitle(pTr("Confirm pantry or freezer food"))
                }
            }
            NavigationLink(pTr("Tell the cook")) { PickupCookView(model: model) }
            if let ledger, let journeyID = model.journey?.id {
                PickupIngredientListLink(ledger: ledger, journeyID: journeyID)
            }
        }.navigationTitle(ledgerText("Use-at-home plan"))
    }
}
