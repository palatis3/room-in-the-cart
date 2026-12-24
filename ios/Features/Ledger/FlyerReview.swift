import CoreDomain
import PhotosUI
import SwiftUI

func flyerText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "FlyerReview")
}

private func flyerFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: flyerText(key), locale: .current, arguments: arguments)
}

/// Keep the shopping instruction separate from an amount of food. A can has no implied weight.
struct FlyerItem: Identifiable {
    let line: ShoppingLine
    let remaining: Quantity?
    let containers: GroceryPackageCount?
    let sizes: [BasketPackage]
    let exclusions: String?
    let words: String
    var id: UUID { line.id }

    static func active(_ line: ShoppingLine, in shop: ShoppingLedger, excluding excluded: Set<UUID>) -> Bool {
        !line.isChecked && !line.isHandled && !line.isTrashed && !excluded.contains(line.id) &&
            shop.outcomeAtCurrentStop(line) == nil && line.eligibleForStop(named: shop.currentStop.name)
    }

    static func list(_ shop: ShoppingLedger, excluding excluded: Set<UUID>) -> [Self] {
        let inputs = shop.quantityInputsByLine()
        let sizes = shop.itemPackages
        let exclusions = shop.listExclusions
        return shop.lines.compactMap { line in
            guard active(line, in: shop, excluding: excluded) else { return nil }
            let sources = inputs.members[line.id] ?? []
            var remaining = try? inputs.quantity(for: line)
            if line.tripPick != nil {
                remaining = try? shop.outstandingQuantity(forLineID: line.id)
                guard remaining != nil else { return nil }
            }
            let containers = GroceryPackageCount(reviewedSources: sources)?.remaining(after: line.packagePick)
            guard remaining?.amount != .zero, containers?.count != 0 else { return nil }
            // A partial pick can leave a numeric balance with no mention of
            // the original measure. A bunch is not an individual piece.
            // Require the shopper to enter planned packs for named counts.
            if containers == nil, remaining?.unit == .count, sources.contains(where: { source in
                guard let quantity = source.quantity, quantity.unit == .count else { return false }
                return GroceryCountMeasure(quantity: quantity, literal: quantity.originalLiteral, name: source.productName) != .plain ||
                    (!source.originalText.isEmpty &&
                     GroceryCountMeasure(quantity: quantity, literal: source.originalText, name: source.productName) != .plain)
            }) { remaining = nil }
            return Self(line: line, remaining: remaining, containers: containers, sizes: sizes[line.id] ?? [],
                        exclusions: exclusions[line.id], words: normalized(line.name))
        }
    }

    static func normalized(_ value: String) -> String {
        let text = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_MX"))
        return text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    var label: String {
        let amount = containers?.shoppingLabel ?? remaining.map { ledgerQuantity($0) }
        return [line.name, amount, line.notes.isEmpty ? nil : line.notes].compactMap { $0 }.joined(separator: " · ")
    }
}

struct FlyerTerms: Equatable {
    var branch: String
    var start = Date()
    var end = Date()
    var confirmed = false

    func issue(shop: ShoppingLedger, today: Date) -> String? {
        let name = ShelfPriceOffer.normalized(branch)
        let stop = ShelfPriceOffer.normalized(shop.currentStop.name)
        guard !name.isEmpty, stop.isEmpty || name == stop else {
            return flyerText("Use the store and branch for this stop.")
        }
        guard let zone = TimeZone(identifier: shop.basis.timeZoneIdentifier) else {
            return flyerText("Check the time zone for this list.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let from = calendar.startOfDay(for: start)
        let until = calendar.startOfDay(for: end)
        let now = calendar.startOfDay(for: today)
        guard from <= until else { return flyerText("The end date is before the start date.") }
        guard from <= now else { return flyerText("This sale hasn’t started yet.") }
        guard until >= now else { return flyerText("This sale has ended.") }
        return confirmed ? nil : flyerText("Check the branch, dates and currency above.")
    }
}

/// Every suggestion is provisional, including an exact name match. The raw wording survives edits.
struct FlyerDeal: Identifiable {
    enum Access: Hashable { case unknown, everyone, eligible, ineligible }
    struct Fields: Equatable {
        var itemID: UUID?
        var total = ""
        var required = ""
        var size = ""
        var unit: UnitOfMeasure?
        var planned = ""
        var access = Access.unknown
    }

    let id = UUID()
    let wording: String
    let uncertain: Bool
    let proposal: ReviewedShelfImage.Proposal
    let memberOnly: Bool
    let currencyEvidence: PrintedCurrencyEvidence
    var fields = Fields() {
        didSet {
            if oldValue != fields { reviewed = false }
        }
    }
    var reviewed = false
    var skipped = false

    init(_ text: String, items: [FlyerItem], uncertain: Bool = false, header: String = "") {
        self.wording = text
        self.uncertain = uncertain
        // Normalize only explicit price bundles. "3 × 500 g" is a size, never a price.
        let priceText = text.replacingOccurrences(of: #"(?i)\b(\d{1,4})\s*[x×]\s*(?=\$|MXN|USD)"#,
                                                  with: "$1 por ", options: .regularExpression)
        let read = ReviewedShelfImage.propose(priceText)
        proposal = read
        currencyEvidence = PrintedCurrencyEvidence(header + "\n" + text)
        let words = " " + FlyerItem.normalized(text) + " "
        memberOnly = (words + FlyerItem.normalized(header)).range(
            of: #"\b(member(ship)?s?|club|loyalty|rewards|tarjeta|socios?|miembros?|membresia|coupon|cupon|limit|limite)\b"#,
            options: .regularExpression) != nil
        let matches = items.filter { !$0.words.isEmpty && words.contains(" " + $0.words + " ") }
        if matches.count == 1 { fields.itemID = matches.first?.id }
        if let amount = read.amountMinor, read.rateQuantity == nil {
            fields.total = NSDecimalNumber(decimal: Decimal(amount) / 100).stringValue
        }
        // A missing count is not evidence of a one-pack price.
        fields.required = read.packages.map(String.init) ?? ""
        if let size = read.packageSize {
            fields.size = size.amount.description
            fields.unit = size.unit
        }
    }

    /// Associate an isolated price with nearby wording only when the layout places it
    /// in the same row or column. Never borrow a second price from a neighboring tile.
    static func detect(_ evidence: CaptureEvidence, bounds: [CGRect], items: [FlyerItem]) -> [Self] {
        let lines = evidence.text.components(separatedBy: "\n")
        let uncertain = Set(evidence.uncertainLines)
        let prices = lines.indices.filter { index in
            let line = lines[index]
            return line.range(of: #"(?i)[$€£¢]|\b(?:USD|MXN)\s*\d|\d\s*(?:USD|MXN)\b|\b\d+[.,]\d\d\b|\b\d+\s*(?:x|por|for)\s*\d+"#,
                              options: .regularExpression) != nil
        }
        let labels = Set(lines.indices).subtracting(prices)
        let header = labels.sorted().map { lines[$0] }.joined(separator: "\n")
        return prices.map { i in
            var parts = [i]
            if bounds.count == lines.count, !lines[i].contains(where: \.isLetter) ||
                lines[i].range(of: #"(?i)^\s*(?:\d+\s*(?:for|por|/)\s*)?(?:USD|MXN|US|MX)?\s*\$"#, options: .regularExpression) != nil {
                let price = bounds[i]
                let near = labels.filter { j in
                    let box = bounds[j]
                    let left = abs(box.midY - price.midY) < max(box.height, price.height) * 0.55 &&
                        box.maxX <= price.minX && price.minX - box.maxX < 0.12
                    let above = box.minY >= price.maxY && box.minY - price.maxY < 0.09 &&
                        (box.contains(CGPoint(x: price.midX, y: box.midY)) || abs(box.midX - price.midX) < 0.06)
                    return left || above
                }
                if near.count == 1, let index = near.first { parts.insert(index, at: 0) }
            }
            let text = parts.map { lines[$0] }.joined(separator: " ")
            return Self(text, items: items, uncertain: parts.contains { uncertain.contains(lines[$0]) }, header: header)
        }
    }

    enum Result: Equatable {
        case blocked(String)
        case ready(ShelfPriceOffer, needed: Int64)
    }

    func result(item: FlyerItem?, shop: ShoppingLedger, terms: FlyerTerms, today: Date) -> Result {
        guard let item, item.id == fields.itemID, item.line.eligibleForStop(named: terms.branch) else {
            return .blocked(flyerText("Choose a grocery still needed at this store."))
        }
        let currency = shop.basis.currency
        guard currencyEvidence.permits(currency),
              proposal.currencyCode == nil || proposal.currencyCode == currency.rawValue else {
            return .blocked(flyerText("The printed currency doesn’t match this list."))
        }
        guard proposal.rateQuantity == nil else {
            return .blocked(flyerText("This is a unit price. Check the total for a whole pack instead."))
        }
        guard let required = Int64(fields.required), (1...10_000).contains(required),
              proposal.packages == nil || proposal.packages == required else {
            return .blocked(flyerText("Check how many packs the advertised total requires."))
        }
        let explicitCount = item.containers?.count
        if let count = explicitCount, count < required {
            return .blocked(flyerFormat("Sale requires %lld packs · You need %lld", required, count))
        }
        guard let unit = fields.unit, let size = try? DinnerEntry.quantity(fields.size, unit: unit),
              size.amount > .zero, unit != .count || size.amount.denominator == 1 else {
            return .blocked(flyerText("Enter the amount in one pack and its unit."))
        }
        guard item.sizes.allSatisfy({ (try? size.converted(to: $0.unit)) == $0.amountPerPack }) else {
            return .blocked(flyerText("This pack size differs from your list."))
        }
        let needed: Int64
        if let explicitCount {
            needed = explicitCount
        } else if let remaining = item.remaining {
            guard let amount = try? remaining.converted(to: unit),
                  let count = try? amount.divided(by: size.amount).roundedUp() else {
                return .blocked(flyerText("The pack and your list use incompatible units."))
            }
            needed = count
        } else if let planned = Int64(fields.planned), (1...10_000).contains(planned) {
            needed = planned
        } else {
            return .blocked(flyerText("Enter how many packs you actually need."))
        }
        guard needed >= required else {
            return .blocked(flyerFormat("Sale requires %lld packs · You need %lld", required, needed))
        }
        guard needed.isMultiple(of: required) else {
            return .blocked(flyerText("You’d need extra packs for a full deal. The price for the remainder is unknown."))
        }
        guard fields.access == .eligible || (fields.access == .everyone && !memberOnly && proposal.conditions == nil) else {
            return .blocked(flyerText("Confirm membership, coupons and purchase limits for this quantity."))
        }
        guard !fields.total.contains("/"), let price = try? DinnerEntry.money(fields.total, currency: currency),
              price.minorUnits > 0, (try? price.multiplied(by: needed / required)) != nil else {
            return .blocked(flyerText("Enter the total price for the advertised number of packs."))
        }
        if let issue = terms.issue(shop: shop, today: today) { return .blocked(issue) }
        guard reviewed, !skipped else { return .blocked(flyerText("Confirm this offer against the flyer.")) }
        let offer = ShelfPriceOffer(product: item.line.name, variant: "", pack: .init(count: required, perPackage: size),
                                    amountMinor: price.minorUnits, currency: currency.rawValue, eligibility: "", tax: nil)
        return .ready(offer, needed: needed)
    }
}

struct FlyerReview: View {
    let shop: ShoppingLedger
    let excluded: Set<UUID>
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @State private var items: [FlyerItem] = []
    @State private var photo: PhotosPickerItem?
    @State private var preview: UIImage?
    @State private var deals: [FlyerDeal] = []
    @State private var terms: FlyerTerms
    @State private var busy = false
    @State private var notice: String?
    @State private var today = Date()
    @FocusState private var typing: Bool

    init(shop: ShoppingLedger, excluded: Set<UUID>) {
        self.shop = shop
        self.excluded = excluded
        _terms = State(initialValue: FlyerTerms(branch: shop.currentStop.name))
    }

    var body: some View {
        WorkingForm {
            if authorize() {
                Section {
                    PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                        if preview == nil {
                            HistoryPanel(flyerText("Choose a flyer screenshot"),
                                detail: flyerText("Find offers for groceries you still need. Check each price and pack before comparing."),
                                pose: .search, tint: DinnerTint.honey, accessory: "photo")
                        } else {
                            WorkingRouteLabel(flyerText("Replace this flyer"), systemImage: "photo").padding(.horizontal)
                        }
                    }
                    .buttonStyle(DinnerPress()).listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("flyer.choose")
                    if busy { ProgressView(captureText("Preparing text for review…")) }
                    if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
                    if let preview {
                        DisclosureGroup(captureText("Compare with the original")) {
                            Image(uiImage: preview).resizable().scaledToFit()
                                .accessibilityLabel(captureText("Selected source photo"))
                        }
                    }
                } footer: {
                    Text(flyerText("Read on this iPhone. Closing clears the preview. Your list and prices stay unchanged."))
                }
                if !busy {
                    if !deals.isEmpty {
                        termsSection
                        let count = deals.filter { !$0.skipped && !$0.reviewed }.count
                        Section {
                            ForEach($deals) { $deal in
                                FlyerDealRow(deal: $deal, shop: shop, items: items, terms: terms, today: today, typing: $typing)
                            }
                        } header: {
                            HistoryHeading(flyerFormat("Offers to review · %lld", Int64(count)), symbol: "tag")
                        } footer: {
                            Text(flyerText("Check alternatives separately. Offers on the same grocery may not combine."))
                        }
                    }
                    if deals.count < CaptureLimits.lines {
                        Button {
                            deals.append(FlyerDeal("", items: items))
                        } label: {
                            ShopActionLabel(flyerText("Enter an offer by hand"), systemImage: "plus.circle")
                        }.accessibilityIdentifier("flyer.manual")
                    }
                }
            }
        }
        .navigationTitle(flyerText("Flyer check")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() } } }
        .keyboardDoneAction(visible: typing, title: ledgerText("Done"), identifier: "flyer.keyboardDone") { typing = false }
        .task(id: photo) { await read(photo) }
        .task {
            while !Task.isCancelled {
                guard let zone = TimeZone(identifier: shop.basis.timeZoneIdentifier) else { return }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                today = Date()
                guard let midnight = calendar.dateInterval(of: .day, for: today)?.end else { return }
                do { try await Task.sleep(for: .seconds(max(1, midnight.timeIntervalSinceNow))) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in today = Date() }
        .onChange(of: terms.branch) { _, _ in terms.confirmed = false }
        .onChange(of: terms.start) { _, _ in terms.confirmed = false }
        .onChange(of: terms.end) { _, _ in terms.confirmed = false }
        .onChange(of: terms) { _, _ in
            for i in deals.indices { deals[i].reviewed = false }
        }
    }

    private var termsSection: some View {
        Section {
            WorkingField(flyerText("Store and branch")) {
                workingTextField(flyerText("Store and branch"), text: $terms.branch).focused($typing)
            }
            DatePicker(flyerText("Valid from"), selection: $terms.start, displayedComponents: .date)
            DatePicker(shelfText("Valid through"), selection: $terms.end, displayedComponents: .date)
            Toggle(flyerFormat("I checked this branch, the dates and the currency (%@).", shop.basis.currency.rawValue),
                   isOn: $terms.confirmed).accessibilityIdentifier("flyer.terms")
            if let issue = terms.issue(shop: shop, today: today) {
                Text(verbatim: issue).foregroundStyle(Theme.warning)
            }
        } header: {
            HistoryHeading(flyerText("Where and when"), symbol: "calendar")
        } footer: {
            Text(verbatim: [shop.title, shop.basis.timeZoneIdentifier].joined(separator: " · "))
        }
        .environment(\.timeZone, TimeZone(identifier: shop.basis.timeZoneIdentifier) ?? .current)
    }

    private func read(_ selection: PhotosPickerItem?) async {
        guard authorize() else { return }
        items = FlyerItem.list(shop, excluding: excluded)
        guard let selection else { return }
        preview = nil
        terms = FlyerTerms(branch: shop.currentStop.name)
        deals = []
        notice = nil
        busy = true
        defer { if !Task.isCancelled { busy = false } }
        do {
            guard let transfer = try await selection.loadTransferable(type: SelectedPhotoTransfer.self) else {
                throw CaptureFailure.imageUnavailable
            }
            try Task.checkCancellation()
            guard authorize(), selection == photo else { return }
            let reading = try await OnDeviceTextCapture().recognizeWithLayout(transfer.data)
            guard authorize(), !Task.isCancelled, selection == photo else { return }
            preview = reading.evidence.previewImageData.flatMap { UIImage(data: $0) }
            deals = FlyerDeal.detect(reading.evidence, bounds: reading.lineBounds, items: items)
            if deals.isEmpty { notice = flyerText("No prices found. Try a closer crop or enter an offer by hand.") }
        } catch {
            guard authorize(), !Task.isCancelled, selection == photo else { return }
            notice = flyerText("Couldn’t read this flyer. Try a smaller image or enter an offer by hand.")
        }
    }
}

private struct FlyerDealRow: View {
    @Binding var deal: FlyerDeal
    let shop: ShoppingLedger
    let items: [FlyerItem]
    let terms: FlyerTerms
    let today: Date
    var typing: FocusState<Bool>.Binding
    @State private var expanded = false
    private var item: FlyerItem? { items.first { $0.id == deal.fields.itemID } }
    private var result: FlyerDeal.Result { deal.result(item: item, shop: shop, terms: terms, today: today) }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if !deal.skipped {
                if deal.uncertain { Label(pantryText("Uncertain image wording"), systemImage: "eye").foregroundStyle(Theme.warning) }
                Picker(flyerText("Match to this list"), selection: $deal.fields.itemID) {
                    Text(flyerText("Choose a grocery")).tag(nil as UUID?)
                    ForEach(items) { row in Text(verbatim: row.label).tag(Optional(row.id)) }
                }.accessibilityIdentifier("flyer.match")
                if let item {
                    Text(verbatim: item.label).font(.headline)
                    if let exclusions = item.exclusions { Text(verbatim: exclusions).foregroundStyle(Theme.warning) }
                    offerFields(item)
                    if case .blocked(let issue) = result {
                        Text(verbatim: issue).font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
                    }
                    Toggle(flyerText("I checked this item, pack size, quantity and total against the flyer."), isOn: $deal.reviewed)
                        .disabled(!canReview).accessibilityIdentifier("flyer.confirm")
                    if case .ready(let offer, _) = result {
                        FlyerPaidComparison(offer: offer, store: terms.branch, asOf: today).id(deal.id)
                    }
                }
            }
            Button(deal.skipped ? flyerText("Review again") : flyerText("Skip this offer")) {
                deal.reviewed = false
                deal.skipped.toggle()
                expanded = !deal.skipped
            }.accessibilityIdentifier("flyer.skip")
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: item?.line.name ?? flyerText("Unmatched offer")).marketJournalTitle(.headline)
                if !deal.wording.isEmpty {
                    Text(verbatim: deal.wording).font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                }
                if deal.skipped {
                    Label(flyerText("Skipped"), systemImage: "minus.circle")
                } else if case .ready(let offer, let needed) = result, let price = offer.amountMinor, let count = offer.pack?.count,
                          let total = try? Money(minorUnits: price, currency: shop.basis.currency).multiplied(by: needed / count) {
                    Label(flyerFormat("Packs needed · %lld · %@", needed, moneyText(total)), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.action).monospacedDigit()
                } else if !expanded, item != nil, case .blocked(let issue) = result {
                    Text(verbatim: issue).font(.footnote).foregroundStyle(Theme.warning)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: deal.fields.itemID) { _, _ in
            deal.fields.planned = ""
            deal.fields.access = .unknown
        }
        .onAppear { if deal.wording.isEmpty { expanded = true } }
    }

    private var canReview: Bool {
        var copy = deal
        copy.reviewed = true
        if case .ready = copy.result(item: item, shop: shop, terms: terms, today: today) { return true }
        return false
    }

    @ViewBuilder private func offerFields(_ item: FlyerItem) -> some View {
        entry(flyerText("Packs for the advertised total"), $deal.fields.required, .numberPad)
        entry(flyerFormat("Total for those packs (%@)", shop.basis.currency.rawValue), $deal.fields.total)
        entry(flyerText("Amount in one pack"), $deal.fields.size)
        Picker(flyerText("Unit on the pack"), selection: $deal.fields.unit) {
            Text(shelfText("Uncertain")).tag(nil as UnitOfMeasure?)
            ForEach(UnitOfMeasure.allCases, id: \.self) { unit in
                Text(verbatim: unit.displayName).tag(Optional(unit))
            }
        }
        if item.remaining == nil && item.containers == nil {
            entry(flyerText("Packs you actually need"), $deal.fields.planned, .numberPad)
        }
        if deal.memberOnly || deal.proposal.conditions != nil {
            Label(flyerText("Check membership or special terms"), systemImage: "person.crop.circle.badge.checkmark")
                .foregroundStyle(Theme.warning)
        }
        Picker(flyerText("Who qualifies?"), selection: $deal.fields.access) {
            Text(shelfText("Uncertain")).tag(FlyerDeal.Access.unknown)
            if !deal.memberOnly && deal.proposal.conditions == nil {
                Text(flyerText("Everyone")).tag(FlyerDeal.Access.everyone)
            }
            Text(flyerText("I meet all the conditions")).tag(FlyerDeal.Access.eligible)
            Text(flyerText("I don’t qualify")).tag(FlyerDeal.Access.ineligible)
        }
    }

    private func entry(_ title: String, _ text: Binding<String>, _ keyboard: UIKeyboardType = .decimalPad) -> some View {
        WorkingField(title) { workingTextField(title, text: text).keyboardType(keyboard).focused(typing) }
    }
}

private struct FlyerPaidComparison: View {
    let offer: ShelfPriceOffer
    let store: String
    let asOf: Date
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var access
    @State private var reader = PickedPriceReader.opening

    var body: some View {
        Group {
            if access?.authorized() == true, pickup.pantryReadIsCurrent, !pickup.hasPendingSave {
                switch reader {
                case .opening: ProgressView(pantryText("Looking up paid prices"))
                case .unavailable: Text(pantryText("Private price history is unavailable."))
                case .ready(let pantry):
                    Text(flyerText("Compare the flyer as a shelf price. Check the same variety and terms before comparing unit prices."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    ShelfPaidPriceView(model: pantry, offer: offer, asOf: asOf, store: store)
                }
            } else { Text(pantryText("Private price history is unavailable.")) }
        }
        .task(id: pickup.privatePantryGeneration) {
            reader.open(authorized: access?.authorized() == true, makePantry: pickup.makePantryModel)
        }
    }
}
