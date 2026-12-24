import CoreDomain
import Foundation
import Observation

func twoHomeText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "TwoHomeShopping")
}

func twoHomeFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: twoHomeText(key), locale: .current, arguments: arguments)
}

/// A single in-memory walk. Only the two list IDs enter from the picker. Resolve
/// both against the same workspace, even if a restored list has identical IDs.
@MainActor @Observable final class TwoHomeShopping {
    struct Home: Identifiable {
        let id: UUID
        let sourceRevision: UUID
        let sourceLabel: String
        let number: Int
        let name: String
        let currency: Currency
        var label: String { twoHomeFormat("Bag %lld · %@", Int64(number), name) }
    }

    struct Row: Identifiable {
        struct ID: Hashable {
            let shop: UUID
            let line: UUID
        }
        let home: Home
        let grocery: TripHandoffRow
        let exclusions: String?
        var id: ID { ID(shop: home.id, line: grocery.id) }
    }

    struct Aisle: Identifiable {
        let id: String
        let rows: [Row]
    }

    struct Summary {
        let picked: [Row]
        let missed: [Row]
        let subtotal: Money?
        let unpriced: Int
    }

    /// Reminders imports retain titles only. Keep the private list and alias
    /// on the review screen. Copy only the bag number and selected groceries.
    struct Checklist: Equatable {
        struct Item: Identifiable, Equatable {
            let id: Row.ID
            let text: String
        }
        let bag: String
        let number: Int
        let source: String
        let items: [Item]

        func text(for selection: Set<Row.ID>) -> String? {
            guard !selection.isEmpty, selection.isSubset(of: Set(items.map(\.id))) else { return nil }
            let heading = twoHomeFormat("Bag %lld · Packed", Int64(number))
            let lines = items.filter { selection.contains($0.id) }.map { "✓ " + $0.text }
            return ([heading] + lines).joined(separator: "\n")
        }
    }

    enum Stage { case picking, checking, summary }
    let homes: [Home]
    let aisles: [Aisle]
    private let workspaceID: UUID
    private let revision: Int64
    private let rowsByHome: [UUID: [Row]]
    private let currencies: [Row.ID: Currency]
    let reviewItems: Set<Row.ID>
    private(set) var skipped = Set<Row.ID>()
    var pending: Set<Row.ID> { reviewItems.subtracting(picked).subtracting(skipped) }
    private(set) var stage = Stage.picking
    private(set) var picked = Set<Row.ID>()
    private(set) var checked = Set<Row.ID>()
    private(set) var amounts = [Row.ID: String]()
    private(set) var invalid = Set<Row.ID>()
    private(set) var prices = [Row.ID: Money]()

    init?(workspace: LedgerWorkspace, workspaceID: UUID, revision: Int64, first: UUID, second: UUID,
          names: [UUID: String] = [:], coveredOnFirst: Set<UUID> = [], review: [UUID: Set<UUID>] = [:]) {
        guard first != second, workspace.selectedShopID == first,
              Set(workspace.shops.map(\.id)).count == workspace.shops.count,
              let a = workspace.shops.first(where: { $0.id == first }),
              let b = workspace.shops.first(where: { $0.id == second }) else { return nil }
        self.workspaceID = workspaceID
        self.revision = revision
        var owners: [Home] = []
        var order: [String] = []
        var sections: [String: [Row]] = [:]
        var reviewIDs = Set<Row.ID>()
        let layout = workspace.listLayout
        func aisleKey(_ label: String) -> String {
            label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        for shop in [a, b] {
            let alias = names[shop.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let source = privateListLabel(shop, among: workspace.shops)
            let home = Home(id: shop.id, sourceRevision: shop.revisionID, sourceLabel: source,
                number: owners.count + 1, name: alias.isEmpty ? source : alias, currency: shop.basis.currency)
            let rules = shop.listExclusions
            // Only the selected list has a live pantry projection. Historical
            // stock choices and cook omissions can prompt review, never hide a row.
            let groups = DepartmentChecklist.outstanding(in: shop, layout: layout,
                excluding: shop.id == first ? coveredOnFirst : [])
            guard !groups.isEmpty else { return nil }
            let choices = workspace.packSelections.filter { $0.shopID == shop.id && $0.sourceWorkspaceID == workspaceID }
            let latest = Dictionary(choices.map { ($0.lineID, $0) }, uniquingKeysWith: { _, new in new })
            let uncertain = (review[shop.id] ?? []).union(latest.values.filter(\.isNoPurchase).map(\.lineID))
            reviewIDs.formUnion(uncertain.map { Row.ID(shop: shop.id, line: $0) })
            owners.append(home)
            order += layout.aisleNames(in: shop)
            for group in groups {
                sections[aisleKey(group.department), default: []] += group.rows.map {
                    Row(home: home, grocery: $0, exclusions: rules[$0.id])
                }
            }
        }
        // Follow the first list's route, then any extra aisles. Matching names
        // sit together, but each row has its own bag, check and line total.
        var seen = Set<String>()
        let route: [Aisle] = (order + [""]).compactMap { label in
            let key = aisleKey(label)
            guard seen.insert(key).inserted, let items = sections[key] else { return nil }
            let sorted = items.sorted {
                $0.grocery.name.localizedStandardCompare($1.grocery.name) == .orderedAscending
            }
            return Aisle(id: label, rows: sorted)
        }
        let rows = route.flatMap(\.rows)
        homes = owners
        aisles = route
        rowsByHome = Dictionary(grouping: rows, by: { $0.home.id })
        currencies = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.home.currency) })
        reviewItems = reviewIDs.intersection(rows.map(\.id))
    }

    func isCurrent(workspaceID: UUID?, revision: Int64, selected: UUID?) -> Bool {
        self.workspaceID == workspaceID && self.revision == revision && selected == homes.first?.id
    }

    func checklist(for owner: UUID, in workspace: LedgerWorkspace, workspaceID: UUID?,
                   revision: Int64, adultAuthorized: Bool) -> Checklist? {
        guard adultAuthorized, stage == .summary, checked == picked,
              isCurrent(workspaceID: workspaceID, revision: revision, selected: workspace.selectedShopID),
              let home = homes.first(where: { $0.id == owner }) else { return nil }
        // Both bindings matter even for a single copy. Never infer an owner
        // from a duplicate display name or a restored list's row identifiers.
        for binding in homes {
            let matches = workspace.shops.filter { $0.id == binding.id }
            guard matches.count == 1, let shop = matches.first, shop.revisionID == binding.sourceRevision,
                  privateListLabel(shop, among: workspace.shops) == binding.sourceLabel else { return nil }
        }
        let items = (rowsByHome[owner] ?? []).filter { checked.contains($0.id) }.map { row in
            let text = row.grocery.text(includePack: false).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Checklist.Item(id: row.id, text: text)
        }
        guard !items.isEmpty else { return nil }
        return Checklist(bag: home.label, number: home.number, source: home.sourceLabel, items: items)
    }

    func toggle(_ id: Row.ID) {
        guard currencies[id] != nil else { return }
        switch stage {
        case .picking:
            skipped.remove(id)
            if !picked.insert(id).inserted {
                picked.remove(id)
                checked.remove(id)
                invalid.remove(id)
                amounts[id] = nil
                prices[id] = nil
            }
        case .checking:
            guard picked.contains(id) else { return }
            if !checked.insert(id).inserted { checked.remove(id) }
        case .summary: break
        }
    }

    func toggleSkip(_ id: Row.ID) {
        guard stage == .picking, reviewItems.contains(id), !picked.contains(id) else { return }
        if !skipped.insert(id).inserted { skipped.remove(id) }
    }

    func setPrice(_ text: String, for id: Row.ID, locale: Locale = .current) {
        guard stage == .picking, picked.contains(id), let currency = currencies[id] else { return }
        amounts[id] = text
        prices[id] = nil
        invalid.remove(id)
        let number = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !number.isEmpty else { return }
        let normalized = number.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard let price = try? ComparisonModel.money(normalized, currency: currency),
              (0...1_000_000_000).contains(price.minorUnits) else {
            invalid.insert(id)
            return
        }
        prices[id] = price
    }

    var canAdvance: Bool {
        switch stage {
        case .picking: !picked.isEmpty && invalid.isEmpty && pending.isEmpty
        case .checking: !picked.isEmpty && checked == picked
        case .summary: false
        }
    }

    func advance() {
        guard canAdvance else { return }
        stage = stage == .picking ? .checking : .summary
    }

    func back() {
        stage = stage == .summary ? .checking : .picking
    }

    func summary(for home: Home) -> Summary {
        let rows = rowsByHome[home.id] ?? []
        let taken = rows.filter { picked.contains($0.id) }
        let known = taken.compactMap { prices[$0.id] }
        // The ledger caps rows per list and we cap the price of each row.
        let amount = Money(minorUnits: known.reduce(0) { $0 + $1.minorUnits }, currency: home.currency)
        return Summary(picked: taken, missed: rows.filter { !picked.contains($0.id) },
                       subtotal: known.isEmpty ? nil : amount, unpriced: taken.count - known.count)
    }
}
