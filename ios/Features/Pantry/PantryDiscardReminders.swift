import CoreDomain
import Foundation

struct PantryDiscardReminder: Equatable {
    let foodID: UUID
    let lotID: UUID
    let reason: String?
    let count: Int
    let smallerPack: Quantity?
}

/// A name is only a hint for an unlinked, unambiguous grocery. Never use a
/// matching word to override a different product the shopper actually selected.
struct PantryDiscardMatches {
    private struct Match {
        let name: String
        let foodID: UUID
        let perPack: [Quantity]
    }

    private var lines: [UUID: Match] = [:]
    private var foodsByLot: [UUID: UUID] = [:]
    var foodIDs: Set<UUID> { Set(lines.values.map(\.foodID)) }

    private static func key(_ name: String) -> String {
        PantryRestockReview.foodName(name).folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    init(shop: ShoppingLedger, lots: [InventoryLot], hidden: Set<UUID>, minimumLinks: [UUID: UUID] = [:]) {
        var products: [String: Set<UUID>] = [:]
        for lot in lots {
            products[Self.key(lot.name), default: []].insert(lot.foodID)
            if (lot.discardedTimes ?? 0) > 0 { foodsByLot[lot.id] = lot.foodID }
        }
        let discarded = Set(foodsByLot.values)
        guard !discarded.isEmpty else { return }

        var links: [UUID: UUID] = [:]
        for batch in shop.importBatches where batch.undoneAt == nil {
            for row in batch.preview.lines {
                if let link = row.pantryProductLink { links[row.id] = minimumLinks[link] ?? link }
            }
        }
        for line in shop.lines where !line.isHandled && !line.isChecked && !line.isTrashed {
            guard let candidates = products[Self.key(line.name)] else { continue }
            let contributions = shop.contributions(forLineID: line.id)
            let linked = Set(contributions.compactMap { links[$0.id] })
            let food: UUID?
            if !linked.isEmpty { food = linked.count == 1 ? linked.first : nil }
            else if candidates.contains(line.id) { food = line.id }
            else { food = candidates.count == 1 ? candidates.first : nil }
            guard let food, candidates.contains(food), discarded.contains(food), !hidden.contains(food) else { continue }
            let sizes = contributions.compactMap { $0.originalPack?.amountPerPack ?? $0.capture?.amountPerPack }
            lines[line.id] = Match(name: line.name, foodID: food, perPack: sizes)
        }
    }

    func reminders(history: [PantryDiscardRow], packs: [ConfirmedPantryPack],
                   reviews: [LedgerPackSelection], ledgerWorkspace: UUID) -> [UUID: PantryDiscardReminder] {
        let events = Dictionary(grouping: history, by: { foodsByLot[$0.lotID] })
        let saved = Dictionary(grouping: packs, by: { Self.key($0.name) })
        let selections = Dictionary(grouping: reviews.filter { $0.sourceWorkspaceID == ledgerWorkspace && !$0.isNoPurchase },
                                    by: { Self.key($0.request.itemName) })
        var result: [UUID: PantryDiscardReminder] = [:]
        for (lineID, match) in lines {
            // The repository orders history newest first, after removing undone events.
            guard let rows = events[match.foodID], let latest = rows.first else { continue }
            let key = Self.key(match.name)
            let known = saved[key] ?? []
            let choices = selections[key] ?? []
            let packages = known.map(\.size) + choices.flatMap {
                [$0.request.offerA.usableQuantity, $0.request.offerB?.usableQuantity].compactMap { $0 }
            }
            let original = known.first { $0.evidenceLotID == latest.lotID || $0.id == match.foodID }
            let current = choices.filter { $0.lineID == lineID }.max { $0.reviewedAt < $1.reviewedAt }
            let reviewed = choices.max { $0.reviewedAt < $1.reviewedAt }
            let reference = match.perPack.first ?? current?.selectedOffer?.usableQuantity ?? original?.size
                ?? reviewed?.selectedOffer?.usableQuantity
            let smaller = Set(match.perPack).count > 1 ? nil :
                Self.smallerPack(than: reference, among: packages, name: match.name)
            guard latest.reason != nil || smaller != nil || rows.count > 1 else { continue }
            result[lineID] = PantryDiscardReminder(foodID: match.foodID, lotID: latest.lotID,
                reason: latest.reason, count: rows.count, smallerPack: smaller)
        }
        return result
    }

    /// Compare actual one-pack sizes only. A shopping total, amount discarded or
    /// remaining shelf count cannot tell us what size a package was.
    static func smallerPack(than reference: Quantity?, among sizes: [Quantity], name: String) -> Quantity? {
        // An unmeasured discard can still have two confirmed pack sizes on file.
        // Show the smaller of those without implying either was purchased.
        guard let basis = reference ?? sizes.first, basis.amount > .zero else { return nil }
        let measure = GroceryCountMeasure(quantity: basis, literal: basis.originalLiteral, name: name)
        var comparable: [(size: Quantity, amount: Rational)] = []
        for size in sizes where size.amount > .zero && size.unit.dimension == basis.unit.dimension {
            guard measure.agrees(with: GroceryCountMeasure(quantity: size, literal: size.originalLiteral, name: name)),
                  let amount = try? size.converted(to: basis.unit) else { continue }
            comparable.append((size, amount))
        }
        guard let upper = reference?.amount ?? comparable.map(\.amount).max() else { return nil }
        return comparable.filter { $0.amount < upper }.max { $0.amount < $1.amount }?.size
    }
}
