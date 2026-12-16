import CoreDomain
import CryptoKit
import Foundation
import LocalStore

/// A code only locates a batch inside an already authorized pantry. It carries
/// neither a URL nor any of the printed food, identity or reservation details.
struct LeftoverCode: Equatable, Hashable {
    private static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
    private static let prefix = "RITC1-"
    let text: String
    var payload: String { Self.prefix + text }

    init(origin: UUID, cook: UUID, lot: UUID) {
        let digest = SHA256.hash(data: Data("ritc.leftovers.v1/\(origin)/\(cook)/\(lot)".utf8))
        text = Self.formatted(String(digest.prefix(12).map { Self.alphabet[Int($0 & 31)] }))
    }

    init?(_ input: String) {
        guard input.utf8.count <= 40, input.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix(Self.prefix) { value.removeFirst(Self.prefix.count) }
        let compact = value.filter { $0 != "-" }
        guard compact.count == 12, compact.allSatisfy(Self.alphabet.contains) else { return nil }
        text = Self.formatted(compact)
        guard value == compact || value == text else { return nil }
    }

    private static func formatted(_ code: String) -> String {
        [code.prefix(4), code.dropFirst(4).prefix(4), code.suffix(4)].joined(separator: "-")
    }
}

struct LeftoverLabel: Identifiable, Equatable {
    let id: UUID
    let basis: InventoryState
    let code: LeftoverCode
    let name: String
    let cookedAt: Date
    let location: InventoryLocation
    let portions: Rational
    let reserved: Rational
    let available: Rational

    var canClaim: Bool { available >= .one }

    static func resolve(_ input: String, in labels: [Self]) -> Self? {
        guard let code = LeftoverCode(input) else { return nil }
        let matches = labels.filter { $0.code == code }
        return matches.count == 1 ? matches.first : nil
    }
}

extension PantryRepository {
    func leftoverLabels(in snapshot: Snapshot) async throws -> [LeftoverLabel] {
        let basis = snapshot.state
        var outputs: [UUID: (food: UUID, cook: UUID, date: Date)] = [:]
        try await visitActiveCooks(basis: basis) { record in
            for output in record.draft.leftovers {
                guard outputs[output.id] == nil else { throw Failure.invalidProvenance }
                outputs[output.id] = (output.foodID, record.draft.id, record.draft.cookedAt)
            }
        }
        guard try await store.inventoryState() == basis, try readPending() == nil else { throw PantryConsumptionFailure.stale }
        try requireAccess()

        // A split keeps the cooking date, but gets its own code and holds.
        let roots = try InventoryLot.splitRoots(in: snapshot.lots)
        let stock = Dictionary(uniqueKeysWithValues: snapshot.availability.lots.map { ($0.id, $0) })
        var codes = Set<LeftoverCode>()
        var labels: [LeftoverLabel] = []
        for lot in snapshot.lots {
            guard let root = roots[lot.id], let output = outputs[root], output.food == lot.foodID,
                  lot.source == .manual(originID: originID, sourceID: lot.id), lot.unit == .count else { continue }
            let code = LeftoverCode(origin: originID, cook: output.cook, lot: lot.id)
            guard codes.insert(code).inserted else { throw Failure.invalidProvenance }
            guard let count = lot.count.quantity?.amount, count > .zero,
                  let row = stock[lot.id], row.issues.isEmpty, let held = row.held, let free = row.free else { continue }
            labels.append(LeftoverLabel(id: lot.id, basis: basis, code: code, name: lot.name, cookedAt: output.date,
                location: lot.location, portions: count, reserved: held.amount, available: free.amount))
        }
        return labels.sorted { ($0.cookedAt, $0.code.text) > ($1.cookedAt, $1.code.text) }
    }
}

extension PantryModel {
    /// Opening or scanning never consumes food. At explicit confirmation,
    /// recheck the cook and revision, then let the normal measured-use journal
    /// verify all allocations again under the write lease before committing.
    func claimLeftover(_ label: LeftoverLabel) async throws {
        guard label.canClaim else { throw PantryConsumptionFailure.insufficientFree }
        guard snapshot?.state == label.basis else { throw PantryConsumptionFailure.stale }
        let labels = try await leftoverLabels()
        guard LeftoverLabel.resolve(label.code.text, in: labels) == label else { throw PantryConsumptionFailure.stale }
        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        let review = try await reviewConsumption([.init(lotID: label.id, use: .amount(one))], basis: label.basis)
        try Task.checkCancellation()
        try await saveConsumption(review)
    }
}
