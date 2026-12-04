import Foundation

extension ShoppingLedger {
    public enum DinnerAdditionStatus: Equatable, Sendable {
        case available, withdrawn, pickedUp, changed
    }

    /// A manual-shaped row may have come from an older recipe, kit or manual entry.
    /// Only a current contribution and its owner-bound receipt prove the recipe origin.
    public func recipeAdditionReceipt(for source: LedgerContribution, workspaceID: UUID,
                                      actor: String, owner: String?) -> DinnerGroceryReceipt? {
        guard source.source == .manual, source.removedAt == nil,
              contributions.contains(source) else { return nil }
        let matches = revisions.compactMap { revision -> DinnerGroceryReceipt? in
            guard let receipt = revision.savedDinnerReceipt, receipt.id == revision.id,
                  revision.operation == "savedDinnerGroceries", receipt.occurrenceID == nil,
                  receipt.belongs(to: actor, owner: owner, workspaceID: workspaceID),
                  receipt.changes.contains(where: { $0.contributionID == source.id && $0.lineID == source.lineID })
            else { return nil }
            return receipt
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// A grocery-only receipt identifies an additive source. A dinner plan must
    /// go through the planner so its meal occurrence and commitments stay linked.
    public func dinnerAdditionStatus(receiptID: UUID, access: DinnerAccessContext,
                                     phase: BasketPhase, at now: Date) throws -> DinnerAdditionStatus {
        try access.validate(shopID: id, at: now, applying: true)
        guard case let .local(workspaceID) = access.scope,
              let index = revisions.firstIndex(where: { $0.id == receiptID }),
              let receipt = revisions[index].savedDinnerReceipt, receipt.id == receiptID,
              receipt.belongs(to: access.actorID, owner: access.receiptOwner, workspaceID: workspaceID),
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
              changesAllowWithdrawal(later, from: line.id)
        else { return .changed }
        return .available
    }

    private func changesAllowWithdrawal(_ later: ArraySlice<LedgerRevision>, from lineID: UUID) -> Bool {
        // commitImport's immutable review identifies the destination chosen for each
        // entry. Its base revision ties it to the edit even when timestamps coincide.
        let batches = Dictionary(grouping: importBatches, by: \.preview.baseRevision)
        for edit in later {
            switch edit.operation {
            case "addManualLine", "savedDinnerGroceries": continue
            case "commitImport":
                guard let matches = batches[edit.number - 1], matches.count == 1, let batch = matches.first,
                      batch.preview.shopID == id, batch.undoneAt == nil else { return false }
                var applied: [UUID] = []
                for entry in batch.preview.lines {
                    switch batch.decisions[entry.id] ?? .addNew {
                    case .skip: continue
                    case .addNew: guard entry.proposedLineID != lineID else { return false }
                    case .addToLine(let target), .mergeDuplicate(let target):
                        guard target != lineID else { return false }
                    }
                    applied.append(entry.id)
                }
                guard applied == batch.contributionIDs else { return false }
            default: return false
            }
        }
        return true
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
