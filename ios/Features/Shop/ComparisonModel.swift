import Foundation
import CoreDomain
import LocalStore

func changeText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "OneChange")
}

func groceryCurrencyLabel(_ key: String, _ currency: Currency) -> String {
    String(format: changeText(key), locale: .current, currency.rawValue)
}

func comparisonCurrencyText(_ currency: Currency) -> String {
    groceryCurrencyLabel("Currency: %@", currency)
}

func packFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: changeText(key), locale: .current, arguments: values)
}

/// An ingredient-specific equality reviewed for one offer, before normalization.
struct ComparisonConversion: Codable, Equatable {
    var sourceLiteral: String
    var targetLiteral: String
    var sourceUnit: UnitOfMeasure
    var targetUnit: UnitOfMeasure
    var sourceNote: String = ""

    func unitBasis() throws -> UnitBasis {
        guard sourceUnit.dimension != targetUnit.dimension,
              sourceLiteral.utf8.count <= StagedListImport.maximumOriginalLineBytes,
              targetLiteral.utf8.count <= StagedListImport.maximumOriginalLineBytes,
              sourceNote.utf8.count <= 2_048,
              let source = try ComparisonModel.quantity(sourceLiteral, sourceUnit), source.amount > .zero,
              let target = try ComparisonModel.quantity(targetLiteral, targetUnit), target.amount > .zero else {
            throw DomainError.invalidInput("conversionBasis")
        }
        return UnitBasis(sourceUnit: sourceUnit, targetUnit: targetUnit,
                         targetAmountPerSourceUnit: try target.amount.divided(by: source.amount), sourceNote: sourceNote,
                         sourceLiteral: sourceLiteral, targetLiteral: targetLiteral)
    }

    @MainActor func readableText() -> String {
        let language = recordsInterfaceLocale.language.languageCode?.identifier
        func original(_ literal: String, unit: UnitOfMeasure) -> String {
            let quantity = try? ComparisonModel.quantity(literal, unit)
            return pQuantity(literal, unit: unit, singular: quantity?.amount == .one, language: language)
        }
        var text = message("Confirmed ingredient conversion: %@ = %@",
                           original(sourceLiteral, unit: sourceUnit), original(targetLiteral, unit: targetUnit))
        if !sourceNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\n" + message("Conversion evidence: %@", sourceNote)
        }
        return text
    }

    @MainActor static func readableText(for basis: UnitBasis) -> String {
        let original = basis.sourceLiteral.flatMap { source in basis.targetLiteral.map { (source, $0) } }
        return ComparisonConversion(sourceLiteral: original?.0 ?? "1",
                                    targetLiteral: original?.1 ?? basis.targetAmountPerSourceUnit.description,
                                    sourceUnit: basis.sourceUnit, targetUnit: basis.targetUnit,
                                    sourceNote: basis.sourceNote).readableText()
    }
}

enum ComparisonPack: String, Codable, Identifiable {
    case a, b
    var id: Self { self }
}

/// Uses the original "a"/"b" values so previously saved choices reopen unchanged.
enum ComparisonExclusion: String, Codable {
    case a, b, both

    /// A positive choice in the interface, stored using the existing exclusion format.
    static func keeping(_ pack: ComparisonPack) -> Self {
        pack == .a ? .b : .a
    }

    func excludes(_ offerID: String) -> Bool { self == .both || rawValue == offerID }
}

/// The underlying comparison still records the arithmetic for every entered offer.
enum TripPackOptions {
    case neither
    case one(PackOffer, OfferResult)
    case both

    init(inputs: ComparisonRequest, result: CoreDomain.ComparisonResult, exclusion: ComparisonExclusion?) {
        let keepA = exclusion?.excludes(inputs.offerA.id) != true
        if let offer = inputs.offerB, let answer = result.offerB, exclusion?.excludes(offer.id) != true {
            self = keepA ? .both : .one(offer, answer)
        } else {
            self = keepA ? .one(inputs.offerA, result.offerA) : .neither
        }
    }
}

/// Original editable literals are retained independently of normalized calculations.
struct ComparisonDraft: Codable, Equatable {
    var id: UUID
    var item = "" { didSet { if item != oldValue { aConversion = nil; bConversion = nil; setAsidePack = nil } } }
    var needed = ""
    var unit: UnitOfMeasure = .count {
        didSet {
            guard unit != oldValue else { return }
            if aUnitChosen == false, aUnit == oldValue, aLabel.isEmpty, aQuantity.isEmpty, aPrice.isEmpty, aConversion == nil { aUnit = unit }
            if bUnitChosen == false, bUnit == oldValue, bLabel.isEmpty, bQuantity.isEmpty, bPrice.isEmpty, bConversion == nil { bUnit = unit }
            aConversion = nil; bConversion = nil
        }
    }
    // An older saved draft has no record of which defaults were explicitly selected.
    // Treat its units as chosen. Only new, untouched packs follow the needed unit.
    private var aUnitChosen: Bool? = false
    private var bUnitChosen: Bool? = false
    var stock = ""
    var protected = ""
    var cap = ""
    var aLabel = "" { didSet { if aLabel != oldValue { aConversion = nil } } }
    var aQuantity = ""
    var aUnit: UnitOfMeasure = .count { didSet { if aUnit != oldValue { aConversion = nil } } }
    var aPrice = ""
    var bLabel = "" { didSet { if bLabel != oldValue { bConversion = nil } } }
    var bQuantity = ""
    var bUnit: UnitOfMeasure = .count { didSet { if bUnit != oldValue { bConversion = nil } } }
    var bPrice = ""
    // Missing in early v1 drafts; each basis belongs only to its current offer.
    var aConversion: ComparisonConversion?
    var bConversion: ComparisonConversion?
    /// A personal choice for this comparison. Both offers remain available for correction.
    var setAsidePack: ComparisonExclusion?
    var singlePack: Bool?
    var hasSecondPackEntries: Bool {
        !bLabel.isEmpty || !bQuantity.isEmpty || !bPrice.isEmpty || bConversion != nil || setAsidePack != nil
    }
    var usesSinglePack: Bool { singlePack == true && !hasSecondPackEntries }

    // Drafts written before currency selection contained US dollar amounts.
    private var priceCurrency: Currency?
    var currency: Currency {
        get { priceCurrency ?? .usd }
        set { if !hasMoneyEntries { priceCurrency = newValue } }
    }
    var hasMoneyEntries: Bool { !aPrice.isEmpty || !bPrice.isEmpty || !cap.isEmpty }

    init(id: UUID = UUID(), currency: Currency = .groceryDefault()) {
        self.id = id
        self.priceCurrency = currency
    }

    fileprivate func hasSameTerms(as previous: Self) -> Bool {
        // Explicitly choosing an existing default affects how a future edit behaves,
        // while today's pack sizes, prices and personal choice remain the same.
        var comparable = self
        comparable.aUnitChosen = previous.aUnitChosen
        comparable.bUnitChosen = previous.bUnitChosen
        comparable.setAsidePack = previous.setAsidePack
        return comparable == previous
    }

    mutating func setPackUnit(_ unit: UnitOfMeasure, for pack: ComparisonPack) {
        switch pack {
        case .a: aUnitChosen = true; aUnit = unit
        case .b: bUnitChosen = true; bUnit = unit
        }
    }

    mutating func setUsableAmount(_ amount: String, unit: UnitOfMeasure, for pack: ComparisonPack) {
        switch pack {
        case .a:
            aQuantity = amount
        case .b:
            bQuantity = amount
        }
        setPackUnit(unit, for: pack)
    }
}

struct SavedPayload: Codable {
    var formatVersion = 1
    var draft: ComparisonDraft
    // Optional to retain compatibility with early draft-only v1 local saves.
    var calculationVersion: String? = nil
    var normalizedRequest: ComparisonRequest? = nil
    var answer: CoreDomain.ComparisonResult? = nil
    var roundingPolicy: String? = nil
    static let currentCalculationVersion = "pack-v1/" + UnitOfMeasure.conversionTableVersion
    static func roundingPolicy(for currency: Currency) -> String {
        "whole-packs-ceiling; " + currency.rawValue + "-cents-exact; per-pack-ceiling-floor"
    }
}

extension SavedPayload {
    /// Render the entered literals and the answer that was stored at save time.
    @MainActor func readableText() throws -> String {
        let inputs = try normalizedRequest ?? ComparisonModel(draft: draft).request()
        let language = recordsInterfaceLocale.language.languageCode?.identifier
        let missing = recordsText("Not entered")
        func original(_ quantity: Quantity?) -> String {
            guard let quantity else { return missing }
            return pQuantity(quantity.originalLiteral, unit: quantity.unit, singular: quantity.amount == .one, language: language)
        }
        var lines = [tr("Item-only comparison"), comparisonCurrencyText(draft.currency),
                     tr("Other groceries, fees and taxes are not included. This does not establish whether the whole pickup fits your budget."),
                     tr("Total amount needed") + ": " + original(inputs.needed),
                     tr("Confirmed usable amount at home") + ": " + original(inputs.confirmedAtHome),
                     tr("Protected portions within the total") + ": " + original(inputs.protectedAmount)]
        if inputs.itemCap != nil { lines.append(groceryCurrencyLabel("Item spending limit (%@, optional)", draft.currency) + ": " + draft.cap) }
        for (heading, offer, price, conversion, result) in [
            (tr("Pack A"), inputs.offerA, draft.aPrice, draft.aConversion, answer?.offerA),
            (tr("Pack B"), inputs.offerB, draft.bPrice, draft.bConversion, answer?.offerB)
        ] {
            guard let offer else { continue }
            lines += ["", offer.label.isEmpty ? heading : heading + " · " + offer.label,
                      tr("Usable amount in one pack") + ": " + original(offer.usableQuantity),
                      groceryCurrencyLabel("Price for one pack (%@)", draft.currency) + ": " + (offer.price == nil ? missing : price)]
            if offer.confirmedConversion != nil, let conversion { lines.append(conversion.readableText()) }
            guard let result else { continue }
            lines.append(result.totalCost.map { message("Item cost to buy enough: %@", moneyText($0)) } ?? tr("Cost unresolved"))
            if let rate = normalizedRequest?.unitPrice(of: offer), let unit = answer?.unit {
                lines.append(comparisonUnitPriceText(rate, in: unit, currency: draft.currency, locale: .current))
            }
            lines += [result.wholePacksText, result.purchasedText(in: draft.unit), result.shortageText(in: draft.unit),
                      result.leftoverText(in: draft.unit), result.itemLimitText, result.unitCeilingText].compactMap { $0 }
            lines += result.issues.map(\.explanation)
            if draft.setAsidePack?.excludes(offer.id) == true {
                lines.append(tr("Set aside for this trip"))
            } else if draft.setAsidePack == nil, answer?.preferredOfferID == offer.id {
                lines.append(tr("Lower cost to buy enough for this item"))
            }
        }
        if let answer {
            switch TripPackOptions(inputs: inputs, result: answer, exclusion: draft.setAsidePack) {
            case .neither:
                lines.append(tr("Both packs are set aside for this trip."))
            case .one(let offer, _) where draft.setAsidePack != nil:
                lines.append(message("Pack kept for this trip: %@", inputs.verdictName(for: offer)))
            default:
                if let summary = answer.purchaseSummary { lines.append(summary) }
            }
        } else {
            lines.append(recordsText("No result was saved with this draft."))
        }
        lines.append(tr("Source: prices and usable amounts you entered. Estimates for this item only."))
        return lines.joined(separator: "\n")
    }
}

extension CoreDomain.ComparisonResult {
    var purchaseSummary: String? {
        guard let offerB, offerA.isResolved, offerB.isResolved, preferredOfferID == nil else { return nil }
        if offerA.packsToBuy == 0 && offerB.packsToBuy == 0 {
            return tr("No packs needed for this item.")
        }
        return tr("Both options cost the same for this need.")
    }
}

extension ComparisonRequest {
    func verdictName(for offer: PackOffer) -> String {
        let fallback = tr(offer.id == offerA.id ? "Pack A" : "Pack B")
        guard !offer.label.isEmpty else { return fallback }
        if let offerB, offerA.label.localizedCaseInsensitiveCompare(offerB.label) == .orderedSame {
            return fallback + " · " + offer.label
        }
        return offer.label
    }
}

/// One usable unit in the requested measure. Rates can be smaller than one cent.
func comparisonUnitPriceText(_ cents: Rational, in unit: UnitOfMeasure, currency: Currency, locale: Locale) -> String {
    comparisonRateLabel(cents, basis: "1 " + unit.comparisonLabel(for: .one), currency: currency, locale: locale).text
}

private func comparisonRateLabel(_ cents: Rational, basis: String, currency: Currency, locale: Locale) -> (amount: String, text: String) {
    let style = groceryMoneyStyle(currency, locale: locale)
        .precision(.fractionLength(2...4)).rounded(rule: .toNearestOrAwayFromZero)
    if cents > .zero, cents.numerator <= (cents.denominator - 1) / 100 {
        let threshold = (Decimal(1) / 10_000).formatted(style)
        return (threshold, packFormat("Less than %1$@ per %2$@", threshold, basis))
    }
    let dollars = Decimal(cents.numerator) / Decimal(cents.denominator) / 100
    // A reduced fraction in cents terminates within four dollar decimals
    // precisely when its denominator divides 100.
    let key = 100 % cents.denominator == 0 ? "%1$@ per %2$@" : "About %1$@ per %2$@"
    let amount = dollars.formatted(style)
    return (amount, packFormat(key, amount, basis))
}

/// Keep the same readable denominator for both shelf prices. Compare the original
/// rational rates, even when two different prices round to the same display value.
struct ComparisonShelfRates {
    let first: String?
    let second: String?
    let verdict: String?

    init(inputs: ComparisonRequest, result: CoreDomain.ComparisonResult, currency: Currency, locale: Locale) {
        guard let unit = result.unit else { first = nil; second = nil; verdict = nil; return }
        let a = inputs.unitPrice(of: inputs.offerA)
        let b = inputs.offerB.flatMap { inputs.unitPrice(of: $0) }
        let scale: (basis: String, factor: Rational)?
        switch unit {
        case .gram, .milliliter:
            scale = (unit == .gram ? "100 g" : "100 mL", try! Rational(100))
        case .kilogram, .liter:
            scale = (unit == .kilogram ? "100 g" : "100 mL", try! Rational(1, 10))
        default: scale = nil
        }
        var basis = "1 " + unit.comparisonLabel(for: .one)
        var firstRate = a, secondRate = b
        if let scale {
            // Extreme, valid inputs may only fit in the original denominator.
            if let scaled = try? (a.map { try $0.multiplied(by: scale.factor) },
                                  b.map { try $0.multiplied(by: scale.factor) }) {
                basis = scale.basis
                (firstRate, secondRate) = scaled
            }
        }
        let aLabel = firstRate.map { comparisonRateLabel($0, basis: basis, currency: currency, locale: locale) }
        let bLabel = secondRate.map { comparisonRateLabel($0, basis: basis, currency: currency, locale: locale) }
        first = aLabel?.text
        second = bLabel?.text
        guard let a, let b, let aLabel, let bLabel, let other = inputs.offerB,
              result.offerA.isResolved, result.offerB?.isResolved == true,
              result.offerA.packsToBuy != 0 else { verdict = nil; return }
        if a == b {
            verdict = packFormat("Same unit price · %@", aLabel.text)
        } else {
            let name = inputs.verdictName(for: a < b ? inputs.offerA : other)
            if aLabel.amount == bLabel.amount {
                verdict = packFormat("%@ has the lower unit price before rounding.", name)
            } else {
                verdict = packFormat("Lower unit price · %1$@ · %2$@", name, a < b ? aLabel.text : bLabel.text)
            }
        }
    }
}

/// Keep ordinary cooking fractions exact. Long conversion fractions need a readable
/// magnitude without modifying the exact value used to choose whole packs.
func comparisonAmountText(_ amount: Rational, locale: Locale = .current) -> String {
    guard amount.denominator > 16 else { return amountText(amount) }
    let value = Decimal(amount.numerator) / Decimal(amount.denominator)
    let style = Decimal.FormatStyle(locale: locale)
    let display = value < 1 ? style.precision(.significantDigits(1...3)) : style.precision(.fractionLength(0...1))
    let number = value.formatted(display)
    if let shown = try? display.parseStrategy.parse(number), shown * Decimal(amount.denominator) == Decimal(amount.numerator) {
        return number
    }
    return message("about %@", number)
}

extension OfferResult {
    var wholePacksText: String? {
        packsToBuy.map { message("Whole packs to buy: %@", $0.formatted()) }
    }
    func purchasedText(in unit: UnitOfMeasure) -> String? {
        purchasedAmount.map { message("Usable amount to buy: %@ %@", comparisonAmountText($0), unit.comparisonLabel(for: $0)) }
    }
    func shortageText(in unit: UnitOfMeasure) -> String? {
        guard let remainingNeed, remainingNeed > .zero else { return nil }
        return message("Still needed: %@ %@", comparisonAmountText(remainingNeed), unit.comparisonLabel(for: remainingNeed))
    }
    func leftoverText(in unit: UnitOfMeasure) -> String? {
        leftover.map { message("Left after the total need: %@ %@", comparisonAmountText($0), unit.comparisonLabel(for: $0)) }
    }
    var unitCeilingText: String? {
        unitCeiling.map { message("Maximum per pack for this item limit: %@", moneyText($0)) }
    }
    var itemLimitText: String? {
        guard let headroom = itemHeadroom else { return nil }
        if headroom.minorUnits < 0 {
            return message("Over the item limit: %@", moneyText(Money(minorUnits: -headroom.minorUnits, currency: headroom.currency)))
        }
        return message("Room within the item limit: %@", moneyText(headroom))
    }
}

enum EntryError: Error { case invalidNumber, precision, unsupportedVersion }

@MainActor final class ComparisonModel: ObservableObject {
    @Published var draft: ComparisonDraft {
        didSet {
            guard draft != oldValue else { return }
            savedAt = nil
            if !draft.hasSameTerms(as: oldValue) {
                comparison = nil
                if draft.setAsidePack != nil { draft.setAsidePack = nil }
            }
        }
    }
    @Published private(set) var comparison: (inputs: ComparisonRequest, result: CoreDomain.ComparisonResult)?
    var result: CoreDomain.ComparisonResult? { comparison?.result }
    @Published var error: String?
    @Published var savedAt: Date?
    @Published var saving = false
    private var savedRevision: Int64
    let clock: () -> Date
    init(draft: ComparisonDraft, savedRevision: Int64 = 0, clock: @escaping () -> Date = Date.init) {
        self.draft = draft
        self.savedRevision = savedRevision
        self.clock = clock
    }

    nonisolated static func rational(_ literal: String) throws -> Rational? {
        let cleaned = literal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        // US English and US Spanish use a period decimal separator. No grouping guesses.
        guard cleaned.count <= 24, cleaned.range(of: #"^[0-9]+(?:\.[0-9]{1,6})?$"#, options: .regularExpression) != nil else { throw EntryError.invalidNumber }
        return try Rational(decimal: cleaned)
    }

    nonisolated static func quantity(_ literal: String, _ unit: UnitOfMeasure) throws -> Quantity? {
        let text = literal.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFraction = text.contains("/") || text.contains { $0.isNumber && !$0.isASCII }
        if hasFraction {
            guard text.utf8.count <= 64, text.allSatisfy({ $0.isNumber || $0 == "/" || ($0.isWhitespace && !$0.isNewline) }) else {
                throw EntryError.invalidNumber
            }
            var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)[...]
            let amount = try ListQuantityParser.takeAmount(from: &tokens)
            guard tokens.isEmpty else { throw EntryError.invalidNumber }
            return Quantity(amount: amount, unit: unit, originalLiteral: literal)
        }
        guard let amount = try rational(literal) else { return nil }
        return Quantity(amount: amount, unit: unit, originalLiteral: literal)
    }

    nonisolated static func money(_ literal: String, currency: Currency = .usd) throws -> Money? {
        let cleaned = literal.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dot = cleaned.firstIndex(of: "."), cleaned.distance(from: cleaned.index(after: dot), to: cleaned.endIndex) > 2 { throw EntryError.precision }
        guard let value = try rational(literal) else { return nil }
        let (scaled, overflow) = value.numerator.multipliedReportingOverflow(by: 100)
        guard !overflow, scaled % value.denominator == 0 else { throw EntryError.precision }
        return Money(minorUnits: scaled / value.denominator, currency: currency)
    }

    func request(includeSecondOffer: Bool? = nil) throws -> ComparisonRequest {
        func confirmedBasis(_ conversion: ComparisonConversion?, sourceUnit: UnitOfMeasure) throws -> UnitBasis? {
            guard let conversion else { return nil }
            guard conversion.sourceUnit == sourceUnit, conversion.targetUnit == draft.unit else {
                throw DomainError.invalidInput("conversionBasis")
            }
            return try conversion.unitBasis()
        }
        return ComparisonRequest(itemName: draft.item,
            needed: try Self.quantity(draft.needed, draft.unit),
            confirmedAtHome: try Self.quantity(draft.stock, draft.unit),
            protectedAmount: try Self.quantity(draft.protected, draft.unit),
            offerA: PackOffer(id: "a", label: draft.aLabel, usableQuantity: try Self.quantity(draft.aQuantity, draft.aUnit), price: try Self.money(draft.aPrice, currency: draft.currency),
                              confirmedConversion: try confirmedBasis(draft.aConversion, sourceUnit: draft.aUnit)),
            offerB: (includeSecondOffer ?? !draft.usesSinglePack) ? PackOffer(id: "b", label: draft.bLabel, usableQuantity: try Self.quantity(draft.bQuantity, draft.bUnit), price: try Self.money(draft.bPrice, currency: draft.currency),
                              confirmedConversion: try confirmedBasis(draft.bConversion, sourceUnit: draft.bUnit)) : nil,
            itemCap: try Self.money(draft.cap, currency: draft.currency),
            currency: draft.currency == .usd ? nil : draft.currency)
    }

    func compare() {
        comparison = nil
        error = nil
        do {
            let inputs = try request()
            comparison = (inputs, try PackComparison.evaluate(inputs))
        } catch DomainError.invalidInput("itemNameTooLong") {
            error = tr("Shorten the item name, then compare again.")
        } catch DomainError.invalidInput("offerANameTooLong") {
            error = tr("Shorten the name for Pack A, then compare again.")
        } catch DomainError.invalidInput("offerBNameTooLong") {
            error = tr("Shorten the name for Pack B, then compare again.")
        } catch { self.error = tr("Enter quantities as nonnegative decimals or fractions, such as 1/3. Use up to six decimal places for quantities and two for prices. Protected portions cannot exceed the total need.") }
    }

    func setAside(_ pack: ComparisonExclusion?) {
        guard pack != draft.setAsidePack else { return }
        draft.setAsidePack = pack
        if result == nil { compare() }
    }

    func save(in store: ComparisonStore?) async {
        guard !saving else { return }
        guard let store else { error = tr("Could not save on this iPhone. Your entries are still here. Try again."); return }
        saving = true
        defer { saving = false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let savedDraft = draft
            let normalized = try request()
            let answer = try PackComparison.evaluate(normalized)
            let payload = try encoder.encode(SavedPayload(draft: savedDraft,
                calculationVersion: SavedPayload.currentCalculationVersion,
                normalizedRequest: normalized, answer: answer,
                roundingPolicy: SavedPayload.roundingPolicy(for: savedDraft.currency)))
            let saved = try await store.save(id: savedDraft.id, title: savedDraft.item, payload: payload, savedAt: clock(),
                                             requiring: [savedDraft.id: savedRevision])
            savedRevision = saved.revision
            if draft == savedDraft {
                savedAt = saved.savedAt
                error = nil
            }
        } catch ComparisonStoreError.staleRevision {
            error = tr("This saved comparison changed. Reopen it to review the latest prices before saving your edits.")
        } catch { Diagnostics.record(.localSaveFailed); self.error = tr("Could not save on this iPhone. Your entries are still here. Try again.") }
    }
}

extension UnitOfMeasure {
    func comparisonLabel(for amount: Rational) -> String {
        guard amount == .one else { return displayName }
        switch self {
        case .count: return tr("item")
        case .ounce: return tr("ounce (weight)")
        case .cup: return tr("US cup")
        case .fluidOunce: return tr("US fluid ounce")
        default: return pUnitLabel(self, singular: true, language: nil)
        }
    }

    var displayName: String {
        switch self {
        case .count: return tr("items")
        case .gram: return tr("grams")
        case .kilogram: return tr("kilograms")
        case .ounce: return tr("ounces (weight)")
        case .pound: return tr("pounds")
        case .milliliter: return tr("milliliters")
        case .liter: return tr("liters")
        case .fluidOunce: return tr("US fluid ounces")
        case .cup: return tr("US cups")
        }
    }
}

func amountText(_ value: Rational) -> String {
    if value.denominator == 1 { return value.numerator.formatted() }
    // Exact fractions prevent rounded display from overstating available food.
    return "\(value.numerator)/\(value.denominator)"
}
func moneyText(_ value: Money) -> String {
    moneyText(value, locale: .current)
}

func moneyText(_ value: Money, locale: Locale) -> String {
    let amount = Decimal(value.minorUnits) / Decimal(100)
    return amount.formatted(groceryMoneyStyle(value.currency, locale: locale))
}

private func groceryMoneyStyle(_ currency: Currency, locale: Locale) -> Decimal.FormatStyle.Currency {
    let style = Decimal.FormatStyle.Currency(code: currency.rawValue, locale: locale)
    return currency == .mxn || locale.region?.identifier == "MX" ? style.presentation(.isoCode) : style
}
