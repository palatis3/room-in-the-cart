import CoreDomain
import Foundation
import LocalStore

/// Private in-store requests refer to list rows, never to shared pickup basket IDs or grocery names.
struct ReceiptRequests: Equatable {
    private(set) var people: [String] = []
    private(set) var requestedBy: [UUID: Set<String>] = [:]

    func alias(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(name.count), name.rangeOfCharacter(from: .letters.union(.decimalDigits)) != nil,
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.union(.newlines).contains($0) }),
              !people.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    mutating func add(_ text: String) {
        if let name = alias(text) { people.append(name) }
    }

    mutating func remove(_ name: String) {
        people.removeAll { $0 == name }
        for id in requestedBy.keys { requestedBy[id]?.remove(name) }
    }

    mutating func toggle(_ person: String, line: UUID) {
        guard people.contains(person) else { return }
        if requestedBy[line]?.remove(person) == nil { requestedBy[line, default: []].insert(person) }
    }

    func names(for line: UUID) -> [String] {
        people.filter { requestedBy[line]?.contains($0) == true }
    }
}

/// All amounts belong to the receipt currency. Picks supply suggestions only, never prices.
struct ReceiptSplit: Equatable {
    enum Adjustment: CaseIterable {
        case tax, discount, refund, fee
        var credit: Bool { self == .discount || self == .refund }
    }

    struct Line: Identifiable, Equatable {
        enum Status { case open, disputed, confirmed }
        let id: UUID
        let printed: ReviewedReceiptDecision?
        let adjustment: Adjustment?
        var pick: String?
        var requestedBy: [String] = []
        var owners: Set<String> = []
        var status: Status = .open
        var entered = ""
        var credit = false

        init(_ row: ReviewedReceiptDecision) {
            id = row.id
            printed = row
            adjustment = nil
        }

        init(_ adjustment: Adjustment) {
            id = UUID()
            printed = nil
            self.adjustment = adjustment
            credit = adjustment.credit
        }

        var amount: Int64? {
            if let saved = printed?.paidMinor { return saved }
            guard let value = ReceiptSplit.cents(entered) else { return nil }
            return credit ? -value : value
        }

        /// Use roster order for both sales and credits. Reversing a line cancels even its odd cents.
        func shares(_ people: [String]) -> [Share]? {
            guard let amount, !owners.isEmpty else { return nil }
            let selected = people.filter(owners.contains)
            guard selected.count == owners.count else { return nil }
            let count = Int64(selected.count)
            let base = amount / count
            let extra = amount % count
            return selected.enumerated().map { index, person in
                let cent: Int64 = Int64(index) < abs(extra) ? (extra < 0 ? -1 : 1) : 0
                return Share(name: person, amount: base + cent)
            }
        }
    }

    struct Share: Equatable {
        let name: String
        let amount: Int64
    }

    struct Balance: Equatable {
        let totals: [Share]
        let remainder: Int64?
        let unresolved: Int
        var ready: Bool { remainder == 0 && unresolved == 0 && totals.count >= 2 }
    }

    var requests: ReceiptRequests
    private(set) var lines: [Line]
    var enteredTotal = ""
    let currency: String
    let savedTotal: Int64?
    var total: Int64? { savedTotal ?? Self.cents(enteredTotal) }

    init(requests: ReceiptRequests, rows: [ReviewedReceiptDecision], header: ReviewedReceiptHeader?) {
        self.requests = requests
        self.lines = rows.map(Line.init)
        self.currency = header?.currencyCode ?? ""
        self.savedTotal = header?.totalMinor
    }

    static func cents(_ text: String) -> Int64? {
        try? Money.minorUnits(decimal: text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "."))
    }

    mutating func match(_ id: UUID, pick: ShoppingLine?) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        let names = pick.map { requests.names(for: $0.id) } ?? []
        lines[index].pick = pick?.name
        lines[index].requestedBy = names
        lines[index].owners = Set(names)
        if lines[index].status == .confirmed { lines[index].status = .open }
    }

    mutating func removePerson(_ name: String) {
        requests.remove(name)
        for index in lines.indices {
            lines[index].requestedBy.removeAll { $0 == name }
            if lines[index].owners.remove(name) != nil, lines[index].status == .confirmed {
                lines[index].status = .open
            }
        }
    }

    mutating func review(_ line: Line, as status: Line.Status) {
        var updated = line
        updated.status = status
        if let index = lines.firstIndex(where: { $0.id == line.id }) {
            lines[index] = updated
        } else if line.adjustment != nil {
            lines.append(updated)
        }
    }

    mutating func removeAdjustment(_ id: UUID) {
        lines.removeAll { $0.id == id && $0.adjustment != nil }
    }

    /// A balanced receipt can still have unassigned or disputed lines, even at zero dollars.
    func balance() -> Balance? {
        var amounts: [String: Int64] = [:]
        var open = 0
        var known: Int64 = 0
        for line in lines {
            if let amount = line.amount {
                let sum = known.addingReportingOverflow(amount)
                guard !sum.overflow else { return nil }
                known = sum.partialValue
            }
            guard line.status == .confirmed, let shares = line.shares(requests.people) else {
                open += 1
                continue
            }
            for share in shares {
                let sum = amounts[share.name, default: 0].addingReportingOverflow(share.amount)
                guard !sum.overflow else { return nil }
                amounts[share.name] = sum.partialValue
            }
        }
        var remainder: Int64?
        if let total {
            let difference = total.subtractingReportingOverflow(known)
            guard !difference.overflow else { return nil }
            remainder = difference.partialValue
        }
        let totals = requests.people.compactMap { person in
            amounts[person].map { Share(name: person, amount: $0) }
        }
        return Balance(totals: totals, remainder: remainder, unresolved: open)
    }
}

extension ReceiptSplit {
    /// Explicit allowlist for the system share sheet. No store, date, source text or IDs.
    func export(agreed: Self?) -> String? {
        guard Currency(rawValue: currency) != nil, agreed == self, let balance = balance(), balance.ready else { return nil }
        return balance.totals.map { share in
            share.name + " · " + (Decimal(share.amount) / 100).formatted(.currency(code: currency).presentation(.isoCode))
        }.joined(separator: "\n")
    }
}
