import Foundation
import Security
import CoreDomain

/// The only grocery data that can cross the network. Keep this public vocabulary
/// aligned with service/src/guest-errand.ts. Never forward an original literal.
struct GuestErrandItem: Encodable, Equatable {
    struct Amount: Encodable, Equatable {
        let n: Int64
        let d: Int64
        let unit: String
    }
    let name: String
    let amount: Amount?

    private static let vocabulary = Set(("""
    milk|leche|eggs|huevos|tortillas|bread|pan|cheese|queso|apples|manzanas|bananas|plátanos|spinach|espinaca|espinacas|potatoes|papas|\
    rice|arroz|dry rice|arroz crudo|cooked rice|arroz cocido|beans|frijoles|dry beans|frijoles secos|cooked beans|frijoles cocidos|\
    chicken|pollo|tomatoes|tomates|jitomates|onions|cebollas|avocados|aguacates|carrots|zanahorias|corn|maíz|lettuce|lechuga|\
    butter|mantequilla|yogurt|yogur|oats|avena|flour|harina|pasta|water|agua|coffee|café|sugar|azúcar|salt|sal|oil|aceite
    """).split(separator: "|").map(String.init))

    var label: String {
        guard let amount, let value = try? Rational(amount.n, amount.d) else { return name }
        if let unit = UnitOfMeasure(rawValue: amount.unit) {
            return name + " · " + amountText(value) + " " + unit.ledgerLabel(for: value)
        }
        if let kind = GroceryPackageCount.Kind(rawValue: amount.unit) {
            return name + " · " + GroceryPackageCount(count: amount.n, kind: kind).shoppingLabel
        }
        return name
    }

    /// Fail the whole selection if a row isn't eligible. No silent omissions.
    static func preview(in shop: ShoppingLedger, ids: [UUID], excluding: Set<UUID>) -> [Self]? {
        guard (1...12).contains(ids.count), Set(ids).count == ids.count else { return nil }
        let eligible = Set(TripHandoffRow.outstanding(in: shop, excluding: excluding).map(\.id))
        let exclusions = shop.itemExclusions
        var result: [Self] = []
        for id in ids {
            guard eligible.contains(id), let line = shop.lines.first(where: { $0.id == id }),
                  vocabulary.contains(line.name.lowercased()), exclusions[id] == nil,
                  shop.pickReviewLabel(for: line) == nil, !shop.isLeftForNextTrip(line) else { return nil }
            let amount: Amount?
            do {
                if let quantity = try shop.quantity(forLineID: id) {
                    amount = Amount(n: quantity.amount.numerator, d: quantity.amount.denominator, unit: quantity.unit.rawValue)
                } else if let packages = GroceryPackageCount(reviewedSources: shop.contributions(forLineID: id)) {
                    amount = Amount(n: packages.count, d: 1, unit: packages.kind.rawValue)
                } else if shop.shoppingRowQuantity(for: line) == nil {
                    amount = nil
                } else { return nil }
            } catch { return nil }
            if let amount, !(1...99999).contains(amount.n) || !(1...1000).contains(amount.d) { return nil }
            result.append(Self(name: line.name, amount: amount))
        }
        return result
    }
}

enum GuestErrandAnswer: String, Codable { case found, short, skipped }

/// A v1 short reply carries no quantity. Only the owner can supply a local
/// amount. Use the same pack and unit rules as the shopping trip editor.
enum GuestErrandPartial {
    case measured(TripMeasure)
    case containers(GroceryPackageCount)

    struct Preview {
        enum Pick { case amount(Rational), packages(GroceryPackageCount) }
        let pick: Pick
        let picked: String
        let remaining: String
    }

    init?(_ item: GuestErrandItem, packages: [BasketPackage]) {
        guard let amount = item.amount, let requested = try? Rational(amount.n, amount.d), requested > .zero else { return nil }
        if let unit = UnitOfMeasure(rawValue: amount.unit) {
            let measure = TripMeasure(need: Quantity(amount: requested, unit: unit, originalLiteral: ""), packages: packages)
            guard packages.isEmpty || measure.perPack != nil else { return nil }
            if let perPack = measure.perPack {
                guard requested > perPack else { return nil }
            } else if unit == .count {
                guard requested.denominator == 1, requested > .one else { return nil }
            }
            self = .measured(measure)
        } else if let kind = GroceryPackageCount.Kind(rawValue: amount.unit), amount.d == 1, amount.n > 1 {
            self = .containers(GroceryPackageCount(count: amount.n, kind: kind))
        } else { return nil }
    }

    var unit: String {
        switch self {
        case .measured(let measure): measure.unit
        case .containers(let packages): packages.kind.label()
        }
    }

    func preview(_ input: String) -> Preview? {
        switch self {
        case .measured(let measure):
            guard let value = measure.physicalAmount(input), value < measure.need.amount,
                  measure.need.unit != .count || value.denominator == 1,
                  let remaining = try? measure.need.amount.subtracting(value) else { return nil }
            return Preview(pick: .amount(value), picked: measure.display(value), remaining: measure.display(remaining))
        case .containers(let need):
            guard let count = Int64(input.trimmingCharacters(in: .whitespacesAndNewlines)),
                  count > 0, count < need.count else { return nil }
            let pick = GroceryPackageCount(count: count, kind: need.kind)
            let rest = GroceryPackageCount(count: need.count - count, kind: need.kind)
            return Preview(pick: .packages(pick), picked: pick.shoppingLabel, remaining: rest.shoppingLabel)
        }
    }
}

/// Bound foreground reads. Manual checks remain available after an error or
/// when the budget runs out. Never poll an answered ticket.
struct GuestErrandRefresh {
    static let interval = 30
    private(set) var remaining = 10
    private(set) var paused = false

    var enabled: Bool { !paused && remaining > 0 }

    mutating func reserve(visible: Bool, waiting: Bool, busy: Bool, expires: Date, now: Date) -> Bool {
        guard enabled, visible, waiting, !busy, expires > now else { return false }
        remaining -= 1
        return true
    }

    mutating func pause() { paused = true }
}

enum GuestErrandAcceptance: Equatable {
    case unchanged, applied, appliedNeedsClose

    // The guest cannot edit a submitted reply. Read it again before applying,
    // then consume it only once the ledger has confirmed a durable save.
    @MainActor static func run(reviewed: [GuestErrandAnswer], canApply: @MainActor () -> Bool,
                               read: @MainActor () async throws -> [GuestErrandAnswer]?,
                               save: @MainActor () async -> Bool, close: @MainActor () async throws -> Void) async throws -> Self {
        guard canApply(), try await read() == reviewed, canApply(),
              await save() else { return .unchanged }
        do {
            try await close()
            return .applied
        } catch {
            return .appliedNeedsClose
        }
    }
}

/// Local-only binding. No names, notes, prices, household identifiers or guest
/// link are persisted. The owner key never appears in the shared URL.
struct GuestErrandTicket: Codable, Equatable {
    let owner: String
    let revision: UUID
    let ids: [UUID]
    let expires: Date

    func review(_ reply: GuestErrandClient.Reply, now: Date = Date()) throws -> [GuestErrandAnswer]? {
        guard now < expires else { throw GuestErrandError.ended }
        guard reply.expires == expires.timeIntervalSince1970, reply.guest == nil, reply.closed == nil,
              reply.answers == nil || reply.answers?.count == ids.count else { throw GuestErrandError.inaccessible }
        return reply.answers
    }

    /// Closing with or without a list edit always echoes the exact v1 reply.
    /// Owner confirmations are never part of the request.
    func closeCommand(_ answers: [GuestErrandAnswer], now: Date = Date()) throws -> GuestErrandClient.Command {
        guard now < expires else { throw GuestErrandError.ended }
        guard (1...12).contains(ids.count), answers.count == ids.count else { throw GuestErrandError.inaccessible }
        return .init(owner: owner, answers: answers)
    }

    func apply(_ answers: [GuestErrandAnswer], selected: Set<UUID>, partials: [UUID: String] = [:],
               in shop: inout ShoppingLedger, excluding: Set<UUID>, now: Date = Date()) throws {
        guard now < expires, shop.revisionID == revision, !selected.isEmpty || !partials.isEmpty,
              answers.count == ids.count,
              selected.isSubset(of: Set(zip(ids, answers).filter { $0.1 == .found }.map { $0.0 })),
              Set(partials.keys).isSubset(of: Set(zip(ids, answers).filter { $0.1 == .short }.map { $0.0 })),
              let items = GuestErrandItem.preview(in: shop, ids: ids, excluding: excluding) else { throw LedgerError.stalePreview }
        var next = shop
        let packages = shop.itemPackages
        for (id, item) in zip(ids, items) {
            if selected.contains(id) {
                try next.setChecked(lineID: id, checked: true, at: now)
            } else if let input = partials[id] {
                guard let review = GuestErrandPartial(item, packages: packages[id] ?? [])?.preview(input)
                else { throw LedgerError.stalePreview }
                switch review.pick {
                case .amount(let value):
                    try next.pickPart(lineID: id, amount: value, expectedRevision: next.revisionID, at: now)
                case .packages(let value):
                    try next.pickPackages(lineID: id, packages: value, expectedRevision: next.revisionID, at: now)
                }
            }
        }
        shop = next
    }
}

enum GuestErrandError: Error { case inaccessible, ended }

struct GuestErrandVault {
    let workspace: UUID
    let shop: UUID
    let origin: URL
    let persona: String

    private static let service = "RoomInTheCart.GuestErrand.v2"
    var account: String {
        [origin.absoluteString, workspace.uuidString, shop.uuidString, persona].joined(separator: "|")
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }

    // Foreground cleanup reads only expiry metadata, never another adult's
    // credential. Persistent references protect replacement tickets.
    @concurrent static func expireOnForeground() async {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnPersistentRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let records = result as? [[String: Any]] else { return }
        for record in records {
            guard let data = record[kSecAttrGeneric as String] as? Data,
                  isExpired(data, now: Date()),
                  let reference = record[kSecValuePersistentRef as String] as? Data else { continue }
            let match = [kSecValuePersistentRef as String: reference]
            SecItemDelete(match as CFDictionary)
        }
    }

    static func isExpired(_ data: Data, now: Date) -> Bool {
        guard let expires = try? JSONDecoder().decode(Date.self, from: data) else { return false }
        return expires <= now
    }
    func current() throws -> GuestErrandTicket? {
        var request = query
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw GuestErrandError.inaccessible }
        return try JSONDecoder().decode(GuestErrandTicket.self, from: data)
    }
    func save(_ ticket: GuestErrandTicket) throws {
        var request = query
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecAttrGeneric as String] = try JSONEncoder().encode(ticket.expires)
        request[kSecValueData as String] = try JSONEncoder().encode(ticket)
        guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw GuestErrandError.inaccessible }
    }
    @MainActor func remove(_ ticket: GuestErrandTicket) throws {
        guard try current() == ticket, SecItemDelete(query as CFDictionary) == errSecSuccess else {
            throw GuestErrandError.inaccessible
        }
    }
}

private final class ErrandNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GuestErrandClient {
    let origin: URL

    /// Only a separately approved build may expose the action. Never select a
    /// host supplied by a received link, a preference or a household session.
    static var approved: Self? {
        guard Bundle.main.object(forInfoDictionaryKey: "GuestErrandsPrivacyApproved") as? Bool == true,
              let address = Bundle.main.object(forInfoDictionaryKey: "HouseholdServiceURL") as? String,
              let url = URL(string: address), url.scheme == "https", let host = url.host,
              address == "https://" + host,
              ["api.roominthecart.com", "room-in-the-cart-staging.vercel.app"].contains(host) else { return nil }
        return Self(origin: url)
    }

    static func ownerKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else { throw GuestErrandError.inaccessible }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    struct Command: Encodable {
        let owner: String
        var reviewed: Bool?
        var items: [GuestErrandItem]?
        var answers: [GuestErrandAnswer]?
    }
    struct Reply: Decodable {
        let guest: String?
        let answers: [GuestErrandAnswer]?
        let closed: Bool?
        let expires: TimeInterval?
    }
    enum Action: String { case create, review, revoke, accept }

    func send(_ action: Action, _ command: Command) async throws -> Reply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: origin.appending(path: "v1/errand/" + action.rawValue))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(command)
        let (data, response) = try await session.data(for: request, delegate: ErrandNoRedirects())
        guard let http = response as? HTTPURLResponse else { throw GuestErrandError.inaccessible }
        if http.statusCode == 410 { throw GuestErrandError.ended }
        guard http.statusCode == 200, data.count <= 1024 else { throw GuestErrandError.inaccessible }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
}
