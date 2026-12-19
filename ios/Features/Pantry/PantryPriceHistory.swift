import CoreDomain
import Foundation
import LocalStore

struct PantryPricePage {
    let standalone: [PrivatePriceEvidence]
    let receipts: [PrivatePriceEvidence]
    let nextStandalone: InventoryPriceRow?
    let nextReceipt: UUID?
    var hasMore: Bool { nextStandalone != nil || nextReceipt != nil }
    let state: InventoryState
}

enum PantryPriceError: Error { case imageAlreadySaved, unchanged }

extension PrivatePriceEvidence {
    /// The editor can reopen “0,5” as “1/2”. A formatting change must not detach a refund.
    func hasSameRecordedDetails(as saved: Self) -> Bool {
        id == saved.id && source == saved.source && foodID == saved.foodID && linkedLotID == saved.linkedLotID &&
        name == saved.name && variant == saved.variant && store == saved.store && branch == saved.branch &&
        mode == saved.mode && date == saved.date && currencyCode == saved.currencyCode && amountMinor == saved.amountMinor &&
        pack?.count == saved.pack?.count && pack?.perPackage.amount == saved.pack?.perPackage.amount &&
        pack?.perPackage.unit == saved.pack?.perPackage.unit && confirmedUsable == saved.confirmedUsable &&
        eligibility == saved.eligibility && taxTreatment == saved.taxTreatment && shelfImage == saved.shelfImage &&
        sourceText == saved.sourceText
    }
}

enum PantryPriceCodec {
    static func row(_ evidence: PrivatePriceEvidence) throws -> InventoryPriceRow {
        try evidence.validate()
        if case .paidReceipt = evidence.source { throw PantryReceiptError.invalid }
        let target: UUID?
        if case .adjustment(let id, _, _) = evidence.source { target = id } else { target = nil }
        return try .init(id: evidence.id, revision: evidence.revision, lotID: evidence.linkedLotID, adjustsPriceID: target,
                         payload: PantryAcquisitionCodec.data(evidence))
    }

    static func evidence(_ row: InventoryPriceRow) throws -> PrivatePriceEvidence {
        let evidence = try JSONDecoder().decode(PrivatePriceEvidence.self, from: row.payload)
        guard try self.row(evidence) == row else { throw PantryReceiptError.invalid }
        return evidence
    }
}
