import CoreDomain
import CryptoKit
import Foundation
import LocalStore

/// A receipt day is a timing signal. Neither a repeated spelling nor a past purchase amount
/// is authority to merge stock, spend reserved food or buy the same quantity again.
struct RecurringShop {
    /// The ledger already supplies the storage boundary. Bind a decision to the adult and
    /// pantry too so a restored or newly activated pantry cannot inherit another person's asks.
    struct Shopper {
        let key: String
        init(owner: String, pantry: UUID) {
            key = Self.digest(owner + "/" + pantry.uuidString)
        }
        func item(_ id: String) -> String { Self.digest(key + "/" + id) }
        private static func digest(_ text: String) -> String {
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct History {
        private struct Visit {
            let receipt: UUID
            let day: Date
            let merchant: String
            let name: String
            let lotID: UUID?
        }

        let calendar: Calendar
        let today: Date
        private let start: Date
        private var visits: [String: [Visit]] = [:]
        private var lineIDs: Set<UUID> = []
        private(set) var receipts: Set<UUID> = []

        init(now: Date, calendar: Calendar) {
            self.calendar = calendar
            let current = calendar.startOfDay(for: now)
            today = current
            start = calendar.date(byAdding: .day, value: -29, to: current) ?? current
        }

        func day(of header: ReviewedReceiptHeader) -> Date? {
            guard let label = header.purchaseDay,
                  let date = MealDay(iso8601: label, timeZoneIdentifier: calendar.timeZone.identifier)?.date else { return nil }
            let day = calendar.startOfDay(for: date)
            return (start...today).contains(day) ? day : nil
        }

        mutating func record(_ header: ReviewedReceiptHeader, lines: [ReviewedReceiptDecision]) {
            guard let day = day(of: header) else { return }
            for line in lines {
                guard line.kind != .missing, line.kind != .chargeOrReturn,
                      let name = ReceiptRestockPreview.foodName(line), lineIDs.insert(line.id).inserted else { continue }
                receipts.insert(header.id)
                visits[PantryRestockReview.normalized(name), default: []].append(
                    Visit(receipt: header.id, day: day, merchant: header.merchant, name: name, lotID: line.lotID))
            }
        }

        /// The owner-scoped store pages by UUID, not purchase date. Include every page,
        /// including receipts kept without a stock entry. Never query the price trail as purchases.
        @MainActor static func read(model: PantryModel, state: InventoryState, now: Date, calendar: Calendar,
                                    authorized: @MainActor () -> Bool) async throws -> Self {
            var history = Self(now: now, calendar: calendar)
            var cursor: UUID?
            repeat {
                try Task.checkCancellation()
                guard authorized(), model.snapshot?.state == state else { throw LedgerError.stalePreview }
                let headers = try await model.reviewedReceiptHeaders(after: cursor)
                for header in headers where history.day(of: header) != nil {
                    guard model.permitsReceiptCopy(header) else { throw LedgerError.stalePreview }
                    var after: UUID?
                    repeat {
                        try Task.checkCancellation()
                        guard authorized() else { throw LedgerError.stalePreview }
                        let page = try await model.currentPurchaseDecisions(header, after: after, expected: state)
                        history.record(header, lines: page)
                        after = page.count == 50 ? page.last?.id : nil
                    } while after != nil
                }
                cursor = headers.count == 30 ? headers.last?.id : nil
            } while cursor != nil
            guard authorized(), model.snapshot?.state == state else { throw LedgerError.stalePreview }
            return history
        }

        fileprivate func staples() -> [Staple] {
            visits.compactMap { key, rows in
                // Two scans of one delivered lot are not two independent purchases.
                var seen = Set<UUID>()
                let unique = rows.sorted { ($0.day, $0.receipt.uuidString) < ($1.day, $1.receipt.uuidString) }
                    .filter { visit in visit.lotID.map { seen.insert($0).inserted } ?? true }
                let byDay = Dictionary(grouping: unique, by: \.day)
                let days = byDay.keys.sorted()
                guard days.count >= 2, let latest = unique.last, let previous = byDay[days[days.count - 2]]?.last else { return nil }
                let gaps = zip(days, days.dropFirst()).compactMap { prior, next in
                    calendar.dateComponents([.day], from: prior, to: next).day
                }.sorted()
                guard gaps.count == days.count - 1, let shortest = gaps.first, let longest = gaps.last else { return nil }
                let daysApart = (gaps[(gaps.count - 1) / 2] + gaps[gaps.count / 2] + 1) / 2
                guard daysApart > 0, let due = calendar.date(byAdding: .day, value: daysApart, to: latest.day) else { return nil }
                return Staple(id: key, name: latest.name, merchant: latest.merchant, lastDay: latest.day, due: due,
                              purchaseDays: days.count, interval: daysApart, irregular: longest > 2 * shortest,
                              pair: [latest.receipt, previous.receipt],
                              lots: Set(unique.compactMap(\.lotID)), lastLot: latest.lotID)
            }
        }
    }

    struct Staple: Identifiable, Equatable {
        let id: String
        let name: String
        let merchant: String
        let lastDay: Date
        let due: Date
        let purchaseDays: Int
        let interval: Int
        let irregular: Bool
        fileprivate let pair: [UUID]
        fileprivate let lots: Set<UUID>
        fileprivate let lastLot: UUID?
    }

    struct Stock {
        let lot: InventoryLot
        let free: Quantity?
    }

    enum Count: Equatable { case empty, held, uncertain }
    struct Row: Identifiable, Equatable {
        let staple: Staple
        let count: Count
        let freeByBatch: [Quantity]
        let skippedTrips: Int
        let askAfter: Date?
        var id: String { staple.id }
        var suggested: Bool { askAfter == nil && count == .empty && skippedTrips < 2 && staple.purchaseDays >= 3 && !staple.irregular }
    }

    struct Group: Identifiable {
        let rows: [Row]
        var id: String { rows[0].id }
    }

    let shopper: Shopper
    let receipts: Int
    let repeated: Int
    let covered: Int
    let rows: [Row]
    private let skipped: [String: Set<UUID>]

    init(history: History, stock: [Stock], lists: PantryRecheck.Lists, needs: [StockNeed],
         reservations: [InventoryReservation], workspace: LedgerWorkspace, shopper: Shopper) {
        self.shopper = shopper
        let staples = history.staples()
        receipts = history.receipts.count
        repeated = staples.count
        let skipped = Self.skippedTrips(in: workspace, shopper: shopper)
        self.skipped = skipped
        let byLot = Dictionary(uniqueKeysWithValues: stock.map { ($0.lot.id, $0) })
        let byFood = Dictionary(grouping: stock, by: \.lot.foodID)
        let byName = Dictionary(grouping: stock) { PantryRestockReview.normalized($0.lot.name) }
        let planned = needs.filter { $0.amount.amount > .zero }
        let plannedIDs = Set(planned.map(\.foodID))
        let plannedNames = Set(planned.map { PantryRestockReview.normalized($0.name) })
        let held = Set(reservations.filter { $0.state != .released }.map(\.foodID))
        let candidates: [Row] = staples.compactMap { staple in
            let foods = Set(staple.lots.compactMap { byLot[$0]?.lot.foodID })
            guard !lists.lines.contains(staple.id), !lists.requests.contains(staple.id),
                  !plannedNames.contains(staple.id), plannedIDs.isDisjoint(with: foods),
                  lists.foodIDs.isDisjoint(with: foods) else { return nil }
            let matches = foods.flatMap { byFood[$0] ?? [] }
            let count: Count
            if matches.contains(where: { $0.lot.count == .haveEnough }) { return nil }
            // A positive balance has no target to compare against. Show the unreserved
            // quantities separately, without combining batches or inferring coverage.
            let freeByBatch = matches.sorted { $0.lot.id.uuidString < $1.lot.id.uuidString }
                .compactMap(\.free).filter { $0.amount > .zero }
            let otherBatch = (byName[staple.id] ?? []).contains { !foods.contains($0.lot.foodID) && $0.free?.amount != .zero }
            if !held.isDisjoint(with: foods) {
                count = .held
            } else if !otherBatch, foods.count == 1, let last = staple.lastLot, let balance = byLot[last],
                      history.calendar.startOfDay(for: balance.lot.confirmedAt) >= staple.lastDay,
                      matches.allSatisfy({ $0.free?.amount == .zero && $0.lot.count.quantity?.amount == .zero }) {
                count = .empty
            } else { count = .uncertain }
            // A civil date follows the shopper across time zones. A future trip selected in the
            // picker must not unmute the item before the shopper asked to see it again.
            let askAfter = workspace.shoppingLists.recurringDate(for: shopper.item(staple.id)).flatMap { day -> Date? in
                guard let date = MealDay(iso8601: day.iso8601, timeZoneIdentifier: history.calendar.timeZone.identifier)?.date,
                      date >= history.today else { return nil }
                let start = history.calendar.startOfDay(for: date)
                return start > history.today ? start : nil
            }
            return Row(staple: staple, count: count, freeByBatch: freeByBatch,
                       skippedTrips: skipped[staple.id]?.count ?? 0, askAfter: askAfter)
        }
        covered = staples.count - candidates.count
        rows = candidates.sorted { ($0.staple.due, $0.id) < ($1.staple.due, $1.id) }
    }

    private func pending(in destination: ShoppingLedger) -> [Row] {
        let handled = Set(destination.lines.filter { !$0.isTrashed }.map { PantryRestockReview.normalized($0.name) })
        return rows.filter { !handled.contains($0.id) && skipped[$0.id]?.contains(destination.id) != true }
    }

    func nextDate(after day: Date, destination: ShoppingLedger) -> Date? {
        pending(in: destination).first { $0.askAfter == nil && $0.staple.due > day && $0.count != .empty }?.staple.due
    }

    func nextAsk(in destination: ShoppingLedger) -> Date? {
        pending(in: destination).compactMap(\.askAfter).min()
    }

    /// A group requires actual co-purchase on both of the last two shopping days.
    /// A common store, same day or similar cadence alone isn't evidence of a shared trip.
    func groups(through day: Date, destination: ShoppingLedger) -> [Group] {
        let due = pending(in: destination).filter { $0.askAfter == nil && ($0.staple.due <= day || $0.count == .empty) }
        let groups = Dictionary(grouping: due, by: \.staple.pair)
        var seen = Set<[UUID]>()
        return due.compactMap { item in
            guard seen.insert(item.staple.pair).inserted, let rows = groups[item.staple.pair] else { return nil }
            return Group(rows: rows)
        }
    }

    /// Count distinct lists, ignoring undone imports, duplicate resolution and unavailable items.
    /// Unreviewed suggestions never enter the ledger and cannot become skips by omission.
    static func skippedTrips(in workspace: LedgerWorkspace, shopper: Shopper) -> [String: Set<UUID>] {
        var trips: [String: Set<UUID>] = [:]
        for shop in workspace.shops {
            // Unattributed imports, stop observations and older list reviews cannot identify
            // who made the decision. The actual lines still participate in list overlap checks.
            var names = Set<String>()
            for batch in shop.importBatches where batch.undoneAt == nil && batch.source == .selectedText &&
                workspace.shoppingLists.ownsRecurringSkip(batch: batch.id, owner: shopper.key) {
                for line in batch.preview.lines where batch.decisions[line.id] == .skip && line.duplicateLineIDs.isEmpty {
                    names.insert(line.name)
                }
            }
            let chosen = Set(shop.lines.filter { !$0.isTrashed && $0.stopObservation?.outcome != .deferred }
                .map { PantryRestockReview.normalized($0.name) })
            // A choice on a different list cannot erase a still-active skip here.
            for key in Set(names.map(PantryRestockReview.normalized)).subtracting(chosen) { trips[key, default: []].insert(shop.id) }
        }
        return trips
    }

    enum Choice { case undecided, add, skip, askLater }
    struct Selection {
        var choice: Choice
        var amount = ""
        var unit = UnitOfMeasure.count
        var askOn: Date?

        @MainActor func quantity() throws -> Quantity? {
            guard !amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            guard let quantity = try LedgerEntry.quantity(amount, unit), quantity.amount > .zero else { throw LedgerError.invalid("quantity") }
            try quantity.validate()
            return quantity
        }
    }

    struct Change {
        struct Ask: Identifiable {
            let id: String
            let name: String
            let day: MealDay
        }

        let id = UUID()
        let destination: ReceiptRestockPreview.Destination
        private let firstList: ShoppingLedger?
        var creating: Bool { firstList != nil }
        let draft: StagedListImport?
        let asks: [Ask]
        private let shopper: Shopper
        private let today: MealDay
        let decisions: [UUID: ImportResolution]
        let kit: ShoppingKit?
        let additions: [ShoppingKitRow]
        let skipped: [String]

        @MainActor init(rows: [Row], selections: [String: Selection], shop: ShoppingLedger, creating: Bool,
                        kitName: String?, shopper: Shopper, today: Date, calendar: Calendar = .current) throws {
            self.shopper = shopper
            self.today = try MealDay(date: today, timeZoneIdentifier: calendar.timeZone.identifier)
            let selected = rows.compactMap { row -> (Row, Selection)? in
                guard let entry = selections[row.id], entry.choice != .undecided else { return nil }
                return (row, entry)
            }
            guard !selected.isEmpty, selected.allSatisfy({ $0.0.askAfter == nil }),
                  Set(selected.map { $0.0.id }).count == selected.count else { throw LedgerError.stalePreview }
            asks = try selected.compactMap { row, selection in
                guard selection.choice == .askLater else { return nil }
                guard let date = selection.askOn, calendar.startOfDay(for: date) > calendar.startOfDay(for: today) else {
                    throw LedgerError.stalePreview
                }
                return Ask(id: shopper.item(row.id), name: row.staple.name,
                           day: try MealDay(date: date, timeZoneIdentifier: calendar.timeZone.identifier))
            }
            let reviewed = selected.filter { $0.1.choice != .askLater }
            let names = reviewed.map { $0.0.staple.name }
            let preview = try ReceiptRestockPreview.make(names: names, shop: shop)
            guard preview.additions == names, (preview.draft?.lines.count ?? 0) == reviewed.count,
                  preview.draft?.lines.allSatisfy({ $0.duplicateLineIDs.isEmpty }) != false else { throw LedgerError.stalePreview }
            var draft = preview.draft
            var decisions: [UUID: ImportResolution] = [:], additions: [ShoppingKitRow] = [], skipped: [String] = []
            for (index, pair) in reviewed.enumerated() {
                guard let line = draft?.lines[index] else { throw LedgerError.stalePreview }
                if pair.1.choice == .skip {
                    skipped.append(line.name)
                    decisions[line.id] = .skip
                } else {
                    let quantity = try pair.1.quantity()
                    draft?.lines[index].quantity = quantity
                    if quantity != nil { draft?.lines[index].unresolvedReason = nil }
                    additions.append(ShoppingKitRow(name: line.name, quantity: quantity))
                    decisions[line.id] = .addNew
                }
            }
            guard !additions.isEmpty || !creating || reviewed.isEmpty else { throw LedgerError.stalePreview }
            if let kitName {
                let title = kitName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.utf8.count <= 512, (1...100).contains(additions.count) else { throw LedgerError.stalePreview }
                kit = ShoppingKit(name: title, rows: additions)
            } else { kit = nil }
            destination = preview.destination
            firstList = creating ? shop : nil
            self.draft = draft
            self.decisions = decisions
            self.additions = additions
            self.skipped = skipped
        }

        func apply(to workspace: inout LedgerWorkspace) throws {
            var next = workspace
            if let firstList {
                guard next.shops.isEmpty else { throw LedgerError.stalePreview }
                if draft != nil {
                    next.shops.append(firstList)
                    next.selectedShopID = firstList.id
                }
            }
            if firstList == nil || draft != nil {
                guard let index = next.shops.firstIndex(where: { $0.id == destination.id }),
                      next.shops[index].title == destination.title,
                      next.shops[index].revisionID == destination.revision else { throw LedgerError.stalePreview }
                if let draft { try next.shops[index].commitImport(draft, decisions: decisions) }
            }
            try next.shoppingLists.recordRecurringReview(asking: Dictionary(uniqueKeysWithValues: asks.map { ($0.id, $0.day) }),
                skippedBatch: skipped.isEmpty ? nil : draft?.id, owner: shopper.key, today: today)
            if let kit { try next.shoppingLists.saveKit(kit, replacing: nil) }
            workspace = next
        }
    }
}
