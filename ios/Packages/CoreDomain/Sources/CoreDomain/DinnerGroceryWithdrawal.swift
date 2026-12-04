import Foundation

extension ShoppingLedger {
    public enum DinnerAdditionStatus: Equatable, Sendable {
        case available, withdrawn, pickedUp, changed
    }

    /// A grocery-only receipt identifies an additive source. A dinner plan must
    /// go through the planner so its meal occurrence and commitments stay linked.
    public func dinnerAdditionStatus(receiptID: UUID, access: DinnerAccessContext,
                                     phase: BasketPhase, at now: Date) throws -> DinnerAdditionStatus {
        try access.validate(shopID: id, at: now, applying: true)
        guard case let .local(workspaceID) = access.scope,
              let index = revisions.firstIndex(where: { $0.id == receiptID }),
              let receipt = revisions[index].savedDinnerReceipt, receipt.id == receiptID,
              receipt.actor == access.actorID, receipt.workspaceID == workspaceID,
              receipt.occurrenceID == nil, receipt.changes.count == 1,
              let row = receipt.changes.first, let amount = row.added, amount.amount > .zero
        else { throw DinnerPlanningError.forbidden }
        let later = revisions.suffix(from: index + 1)
        if later.contains(where: { $0.operation == "withdrawDinnerAddition:" + receiptID.uuidString }) { return .withdrawn }
        guard let line = lines.first(where: { $0.id == row.lineID }) else { return .changed }
        if line.isChecked || line.tripPick != nil || line.packagePick != nil || line.pickedPrice != nil { return .pickedUp }
        guard phase == .draft, !line.isTrashed, !line.isHandled, line.name == row.name,
              let source = contributions.first(where: { $0.id == row.contributionID }),
              source.removedAt == nil, source.source == .manual, source.lineID == line.id,
              source.quantity == amount, source.productName == row.name,
              !allocations.contains(where: { $0.supplyContributionID == source.id || $0.demandContributionID == source.id }),
              // Older revisions lack row-level edit history. Only these subsequent
              // operations are known to append without rewriting an existing source.
              later.allSatisfy({ $0.operation == "addManualLine" || $0.operation == "savedDinnerGroceries" })
        else { return .changed }
        return .available
    }

    public mutating func withdrawDinnerAddition(receiptID: UUID, expectedRevision: UUID,
                                                access: DinnerAccessContext, phase: BasketPhase, at now: Date) throws {
        let status = try dinnerAdditionStatus(receiptID: receiptID, access: access, phase: phase, at: now)
        if status == .withdrawn { return }
        guard status == .available, revisionID == expectedRevision,
              let source = revisions.first(where: { $0.id == receiptID })?.savedDinnerReceipt?.changes.first?.contributionID
        else { throw DinnerPlanningError.stalePreview }
        try removeDinnerAddition(source, receiptID: receiptID, at: now)
    }
}
