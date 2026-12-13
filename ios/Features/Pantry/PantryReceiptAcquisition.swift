import CoreDomain
import CryptoKit
import Foundation
import LocalStore

struct ReceiptImportDraft: Equatable {
    static let selectionLimit = 50

    enum Treatment: Hashable, Codable {
        case skip, receiptOnly, add, keptSome, eaten, missing, chargeOrReturn, link(UUID)

        var receiptEffect: String {
            switch self {
            case .skip: "Excluded from the final receipt. Nothing goes into Pantry."
            case .add, .keptSome: "Keeps the line on the receipt and adds the usable amount to Pantry."
            case .receiptOnly, .eaten, .missing, .chargeOrReturn, .link: "Keeps the line on the receipt without adding pantry stock."
            }
        }

        var recordsStock: Bool {
            switch self {
            case .add, .keptSome, .link: true
            case .skip, .receiptOnly, .eaten, .missing, .chargeOrReturn: false
            }
        }
    }
    struct Line: Identifiable, Equatable {
        let id: UUID
        let ordinal: Int
        let original: String
        var documentLine: ReceiptAcquisition.DocumentLine?
        var printed: ReceiptPrintedEvidence?
        var sourceName: String?
        var nameBeforeAlias: String?
        var appliedAlias: InventoryReceiptAlias?

        mutating func use(_ alias: InventoryReceiptAlias) {
            if appliedAlias == nil { nameBeforeAlias = name }
            appliedAlias = alias
            name = alias.product
        }

        mutating func clearAlias() {
            if let nameBeforeAlias { name = nameBeforeAlias }
            self.nameBeforeAlias = nil
            appliedAlias = nil
        }
        mutating func usePrintedQuantity() {
            guard let quantity = printed?.quantity, let printedUnit = printed?.unit else { return }
            if unit != printedUnit { usable = "" }
            unit = printedUnit; received = quantity
        }
        var confirmedPackID: UUID? = nil
        var packageCode: CapturedBarcode? = nil
        var name: String
        // A resumed reminder carries no lot identity and cannot authorize a stock change.
        var needsDeliveryChoice = false
        var treatment: Treatment = .skip {
            didSet { if treatment != .skip { needsDeliveryChoice = false } }
        }
        var received: String = ""
        var usable: String = ""
        var unit: UnitOfMeasure = .count
        var location: InventoryLocation = .cupboard
        var namedPlace: InventoryNamedPlace?
        // An absent flag keeps the existing physical choice in older protected drafts.
        var needsPlaceChoice: Bool?
        var place: PantryPlace? {
            get { needsPlaceChoice == true ? nil : .init(location: location, namedPlace: namedPlace) }
            set {
                needsPlaceChoice = newValue == nil
                namedPlace = newValue?.namedPlace
                if let newValue { location = newValue.location }
            }
        }
        var selectedIntact = false
        var comparedOrderLine: ReceiptAcquisition.OrderMatch?
        var comparedPickup: ReceiptAcquisition.SavedPickup?
        var checkedPack = false
        var paid: String = ""
        func permitsPayment(in currency: Currency) -> Bool {
            printed?.permitsPayment(in: currency) ?? PrintedCurrencyEvidence(original).permits(currency)
        }
        func paidTotal(in currency: Currency) throws -> Money? {
            let value = paid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            guard permitsPayment(in: currency) else { throw PantryReceiptError.invalid }
            return try Money(decimal: value.replacingOccurrences(of: ",", with: "."), currency: currency)
        }
        var canComparePurchase: Bool { documentLine?.stage != .order && printed?.kind != .date && printed?.kind != .adjustment }
    }

    let draftID: UUID
    let workspaceID: UUID
    let savedPickup: ReceiptAcquisition.SavedPickup?
    let imageDigest: Data?
    let documentLayoutID: UUID?
    var firstSectionDigest: Data? = nil
    var supportsRescan = true
    var rescanDecision: ReceiptRescanDecision?
    var merchant: String
    var language = Bundle.main.preferredLocalizations.first?.hasPrefix("es") == true ? "es" : "en"
    var currency: Currency = .groceryDefault()
    var canChangeCurrency: Bool {
        receiptTotal.isEmpty && lines.allSatisfy { $0.paid.isEmpty }
    }
    mutating func changeCurrency(_ next: Currency) {
        guard canChangeCurrency else { return }
        currency = next
    }
    var permitsReceiptTotal: Bool {
        if let printedPaidTotal, !PrintedCurrencyEvidence(printedPaidTotal.wording).permits(currency) { return false }
        return lines.filter { $0.original.contains(#/(?i)^\s*(?:grand total|total pagado|total paid|total del pedido|total a pagar|total)\b/#) }
            .allSatisfy { $0.permitsPayment(in: currency) }
    }

    var tracksPutaway = false
    var receiptTotal = ""
    var printedPaidTotal: ExtractedReceiptDocument.PrintedPaidTotal?
    var overlapChoices: [UUID: PutawayOverlap.Choice] = [:]
    var reference = ""
    // A nil zone is reserved for an identified legacy receipt during a replay.
    var purchaseTimeZone: TimeZone?
    var purchaseDate: Date
    var purchaseDay: MealDay? {
        purchaseTimeZone.flatMap { try? MealDay(date: purchaseDate, timeZoneIdentifier: $0.identifier) }
    }
    var printedDate: ReceiptPrintedDate?
    var dateConfirmed = false
    var hasOpenedComparison = false
    var lines: [Line]

    init(source: SourceMediaRecord, fromSavedPickup: Bool = false, lots: [InventoryLot] = [], now: Date = Date(), timeZone: TimeZone = .current, locale: Locale = .current) throws {
        try source.validate()
        guard source.target.kind == .receiptEvidence, !source.receiptLines.isEmpty else { throw ScanFailure.needsReview }
        savedPickup = fromSavedPickup ? .init(originID: source.target.workspaceID, id: source.target.containerID) : nil
        draftID = source.id
        workspaceID = source.target.workspaceID
        documentLayoutID = source.documentLayoutID
        firstSectionDigest = source.firstSectionDigest
        imageDigest = source.documentDigest ?? source.imageJPEG.map { Data(SHA256.hash(data: $0)) }
        currency = PrintedCurrencyEvidence.reviewCurrency(for: source.receiptLines.flatMap { [$0.originalText, $0.reviewedText, $0.priceNote] }, locale: locale)
        merchant = source.reviewedLabel
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        purchaseTimeZone = timeZone
        printedDate = ReceiptPrintedDate.unique(in: source.receiptLines, now: now, calendar: calendar)
        purchaseDate = printedDate?.day ?? calendar.startOfDay(for: now)
        var knownStorage: [String:Set<InventoryLocation>] = [:]
        for lot in lots { knownStorage[InventoryReceiptAlias.key(lot.name), default: []].insert(lot.location) }
        let linkedAmountIDs = Set(source.receiptLines.compactMap(\.linkedAmountLineID))
        let rawWordingByID = Dictionary(uniqueKeysWithValues: source.receiptLines.map { ($0.id, $0.originalText) })
        lines = source.receiptLines.enumerated().compactMap { ordinal, line in
            guard !linkedAmountIDs.contains(line.id) else { return nil }
            let printed = ReceiptPrintedEvidence(line, knownStorage: knownStorage)
            let name = printed.name ?? (ReceiptPrintedEvidence.isReceiptDetail(line.reviewedText) ? "" : line.reviewedText)
            let rawAmount = line.linkedAmountLineID.flatMap { rawWordingByID[$0] }
            let original = [line.originalText, line.interveningPrintedSize, rawAmount].compactMap { $0 }.joined(separator: "\n")
            return Line(id: line.id, ordinal: line.documentLine?.ordinal ?? ordinal, original: original, documentLine: line.documentLine,
                printed: printed, sourceName: name, name: name, location: printed.storage ?? .cupboard)
        }
    }

    var selectedPurchaseDate: Date {
        get { purchaseDate }
        set {
            if purchaseDate != newValue {
                purchaseDate = newValue
                dateConfirmed = false
            }
        }
    }

    mutating func clearAliases() {
        for index in lines.indices { lines[index].clearAlias() }
    }

    var receiptID: UUID {
        ReceiptAcquisition.receiptID(merchant: cleaned(merchant), transactionReference: cleaned(reference).isEmpty ? nil : cleaned(reference),
                                     imageDigest: imageDigest, draftID: draftID)
    }

    var evidenceIdentities: [UUID] {
        var ids: [UUID] = []
        if let imageDigest { ids.append(ReceiptAcquisition.imageIdentity(imageDigest)) }
        if !cleaned(reference).isEmpty { ids.append(receiptID) }
        return ids
    }

    var selectedLines: [Line] { lines.filter { $0.treatment != .skip } }

    var stockLines: [Line] { lines.filter { $0.treatment.recordsStock } }

    var firstUncheckedPack: Line? {
        guard tracksPutaway else { return nil }
        return stockLines.first { $0.needsPackReview && !$0.checkedPack }
    }

    mutating func usePrintedPaidTotal() {
        guard tracksPutaway, permitsReceiptTotal, receiptTotal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let printedPaidTotal, PrintedCurrencyEvidence(printedPaidTotal.wording).permits(currency) else { return }
        receiptTotal = printedPaidTotal.amount
    }

    func facts(receiptID: UUID, snapshot: PantryRepository.Snapshot, at now: Date, lineDocumentID: UUID? = nil) throws -> [ReceiptAcquisition] {
        guard snapshot.state.workspaceID == workspaceID, dateConfirmed, purchaseDate <= now,
              purchaseTimeZone == nil || purchaseDay != nil,
              !cleaned(merchant).isEmpty else { throw PantryReceiptError.invalid }
        let selected = stockLines
        guard (1...Self.selectionLimit).contains(selectedLines.count) else { throw PantryReceiptError.selection }
        return try selected.map { row in
            guard let received = try ComparisonModel.quantity(row.received, row.unit),
                  let usable = try ComparisonModel.quantity(row.usable, row.unit) else { throw PantryReceiptError.invalid }
            if tracksPutaway, row.needsPackReview, !row.checkedPack { throw PantryReceiptError.invalid }
            let lineID = ReceiptAcquisition.lineID(receiptID: receiptID, ordinal: row.ordinal, document: lineDocumentID)
            let lotID: UUID, foodID: UUID, stock: ReceiptAcquisition.Stock
            switch row.treatment {
            case .skip, .receiptOnly, .eaten, .missing, .chargeOrReturn: throw PantryReceiptError.invalid
            case .add, .keptSome:
                guard row.place != nil else { throw PantryReceiptError.invalid }
                try row.namedPlace?.validate()
                if tracksPutaway {
                    guard usable.amount > .zero, row.treatment != .keptSome || usable.amount < received.amount else {
                        throw PantryReceiptError.invalid
                    }
                }
                lotID = ReceiptAcquisition.identity(["lot", workspaceID.uuidString, lineID.uuidString])
                foodID = row.appliedAlias?.foodID ?? row.confirmedPackID ?? lotID
                stock = .added(location: row.location)
            case .link(let id):
                guard let lot = snapshot.lots.first(where: { $0.id == id }),
                      let key = PantryReceiptDelivery.fragment(of: lot), received.unit == lot.unit else { throw PantryReceiptError.stale }
                if let alias = row.appliedAlias, alias.foodID != lot.foodID { throw PantryReceiptError.stale }
                lotID = id; foodID = lot.foodID; stock = .linked(fragment: key)
            }
            let fact = try ReceiptAcquisition(receiptID: receiptID, ordinal: row.ordinal, lotID: lotID,
                foodID: foodID, merchant: cleaned(merchant), purchaseDate: purchaseDate,
                transactionReference: cleaned(reference).isEmpty ? nil : cleaned(reference), imageDigest: imageDigest,
                originalLine: row.original, name: cleaned(row.name), received: received, usable: usable,
                paidLineTotal: row.paidTotal(in: currency), stock: stock, savedPickup: row.comparedPickup ?? savedPickup, documentLine: row.documentLine, lineDocumentID: lineDocumentID, purchaseDay: purchaseDay, currency: currency, orderMatch: row.comparedOrderLine)
            try fact.validate()
            return fact
        }
    }

    static func containsWording(_ wording: String, in original: String) -> Bool {
        let key = InventoryReceiptAlias.key(wording)
        guard !key.isEmpty else { return false }
        return (" " + InventoryReceiptAlias.key(original) + " ").contains(" " + key + " ")
    }

    private func cleaned(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum PantryReceiptError: Error { case invalid, selection, stale, changedEvidence }
struct PantryReceiptReview: Identifiable {
    let id: UUID
    let workspaceID: UUID
    let revision: Int64
    let facts: [ReceiptAcquisition]
    let existing: Set<UUID>
    let batch: InventoryBatch?
    var putaway: ReviewedPutawayReceipt? = nil
    var sourceDraftID: UUID? = nil
    var newPlaces: [UUID: InventoryNamedPlace] = [:]

    var newStockFacts: [ReceiptAcquisition] {
        facts.filter { fact in
            guard !existing.contains(fact.lineID) else { return false }
            if case .added = fact.stock { return true }
            return false
        }
    }

    var newStockLineCount: Int { newStockFacts.count }
}

struct ReceiptPutawayRequest: Encodable {
    let acquisitions: [InventoryAcquisitionRow]
    let bindings: [InventoryReceiptBinding]
    let review: ReviewedPutawayReceipt?
    var newPlaces: [String: InventoryNamedPlace]? = nil
}

enum PantryAcquisitionCodec {
    static func validateLot(_ row: ReceiptAcquisition, lot: InventoryLot?) throws {
        guard let lot, lot.id == row.lotID, lot.foodID == row.foodID,
              case .receipt(_, let key) = lot.source else { throw PantryReceiptError.invalid }
        switch row.stock {
        case .added:
            guard key.sourceEventID == "receipt-acquisition/" + row.receiptID.uuidString,
                  key.orderLineID == row.lineID, key.branchID == row.merchant, key.segmentID == String(row.ordinal) else { throw PantryReceiptError.invalid }
        case .linked(let fragment):
            guard key == fragment else { throw PantryReceiptError.invalid }
        }
    }

    static func record(_ row: InventoryAcquisitionRow) throws -> ReceiptAcquisition {
        let value = try JSONDecoder().decode(ReceiptAcquisition.self, from: row.payload)
        try value.validate()
        guard value.id == row.id, value.receiptID == row.receiptID, value.lineID == row.lineID, value.lotID == row.lotID,
              value.revision == row.revision, value.supersedesID == row.supersedesID else { throw PantryReceiptError.invalid }
        guard try self.row(value) == row else { throw PantryReceiptError.invalid }
        return value
    }
    static func row(_ value: ReceiptAcquisition) throws -> InventoryAcquisitionRow {
        try value.validate()
        return .init(id: value.id, receiptID: value.receiptID, lineID: value.lineID, lotID: value.lotID, revision: value.revision,
                     supersedesID: value.supersedesID, payload: try data(value),
                     imageIdentity: value.imageDigest.map(ReceiptAcquisition.imageIdentity),
                     transactionIdentity: value.transactionReference.map {
                         ReceiptAcquisition.receiptID(merchant: value.merchant, transactionReference: $0, imageDigest: nil, draftID: value.receiptID)
                     })
    }
    static func data<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}
