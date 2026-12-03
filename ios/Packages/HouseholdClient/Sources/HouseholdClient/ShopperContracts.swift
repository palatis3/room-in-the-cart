import Foundation

enum GroceryWireCurrency: String, Codable, Sendable {
    case usd = "USD"
    case mxn = "MXN"

    static func supports(_ code: String) -> Bool { Self(rawValue: code) != nil }
}

/// Private shopper projections are separate from contributor request responses.
public struct ShopperBasketLine: Codable, Equatable, Identifiable, Sendable {
    public var id: String { lineId }
    public let lineId: String; public let originalItem: String; public let packs: Int
    public let unitPriceMinor: Int?; public let feeEligible: Bool
    public init(lineId: UUID = UUID(), originalItem: String, packs: Int, unitPriceMinor: Int?, feeEligible: Bool) {
        self.lineId = lineId.uuidString.lowercased(); self.originalItem = originalItem; self.packs = packs
        self.unitPriceMinor = unitPriceMinor; self.feeEligible = feeEligible
    }
    private enum CodingKeys: String, CodingKey { case lineId, originalItem, packs, unitPriceMinor, feeEligible }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(lineId, forKey: .lineId); try values.encode(originalItem, forKey: .originalItem)
        try values.encode(packs, forKey: .packs); try values.encode(unitPriceMinor, forKey: .unitPriceMinor)
        try values.encode(feeEligible, forKey: .feeEligible)
    }
}
public struct ShopperQuote: Codable, Equatable, Sendable {
    public struct Fee: Codable, Equatable, Sendable {
        public let kind: String; public let amountMinor: Int?; public let thresholdMinor: Int?
        public let belowMinor: Int?; public let aboveMinor: Int?
        public static func fixed(_ amount: Int?) -> Self { .init(kind: "fixed", amountMinor: amount, thresholdMinor: nil, belowMinor: nil, aboveMinor: nil) }
        public static func threshold(_ threshold: Int, below: Int?, above: Int?) -> Self { .init(kind: "threshold", amountMinor: nil, thresholdMinor: threshold, belowMinor: below, aboveMinor: above) }
        private enum CodingKeys: String, CodingKey { case kind, amountMinor, thresholdMinor, belowMinor, aboveMinor }
        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(kind, forKey: .kind)
            switch kind {
            case "fixed": try values.encode(amountMinor, forKey: .amountMinor)
            case "threshold":
                guard let thresholdMinor else { throw ClientError.configuration }
                try values.encode(thresholdMinor, forKey: .thresholdMinor)
                try values.encode(belowMinor, forKey: .belowMinor); try values.encode(aboveMinor, forKey: .aboveMinor)
            default: throw ClientError.configuration
            }
        }
    }
    private let wireCurrency: GroceryWireCurrency
    public var currency: String { wireCurrency.rawValue }
    public let scope: String; public let complete: Bool; public let capMinor: Int?
    public let capScope: String; public let fee: Fee; public let taxesMinor: Int?
    public let depositsMinor: Int?; public let discountsMinor: Int?; public let observedAt: String; public let expiresAt: String
    public init(scope: String, complete: Bool, capMinor: Int?, capScope: String, fee: Fee,
                taxesMinor: Int?, depositsMinor: Int?, discountsMinor: Int?, observedAt: Date, expiresAt: Date,
                currency: String = "USD", preservingTimestampsFrom original: ShopperQuote? = nil) throws {
        let amounts = [capMinor, fee.amountMinor, fee.thresholdMinor, fee.belowMinor, fee.aboveMinor, taxesMinor, depositsMinor, discountsMinor].compactMap { $0 }
        guard let wireCurrency = GroceryWireCurrency(rawValue: currency), ["wholeCheckout", "item", "dinner"].contains(scope), ["wholeCheckout", "item", "dinner", "unknown"].contains(capScope),
              ["fixed", "threshold"].contains(fee.kind), amounts.allSatisfy({ (0...1_000_000_000).contains($0) }),
              observedAt.timeIntervalSince1970.isFinite, expiresAt.timeIntervalSince1970.isFinite, expiresAt > observedAt else { throw ClientError.configuration }
        self.wireCurrency = wireCurrency; self.scope = scope; self.complete = complete; self.capMinor = capMinor; self.capScope = capScope; self.fee = fee
        self.taxesMinor = taxesMinor; self.depositsMinor = depositsMinor; self.discountsMinor = discountsMinor
        self.observedAt = Self.timestamp(observedAt, original: original?.observedAt)
        self.expiresAt = Self.timestamp(expiresAt, original: original?.expiresAt)
        // The service compares the serialized instants at millisecond precision.
        guard let observation = HistoryValidation.date(self.observedAt), let expiry = HistoryValidation.date(self.expiresAt),
              expiry > observation else { throw ClientError.configuration }
    }
    private static func timestamp(_ date: Date, original: String?) -> String {
        // Retain the service's exact offset and fractional digits when its field was untouched.
        if let original, HistoryValidation.date(original) == date { return original }
        let formatter = ISO8601DateFormatter()
        if date.timeIntervalSince1970.rounded(.down) != date.timeIntervalSince1970 {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        return formatter.string(from: date)
    }
    private enum CodingKeys: String, CodingKey { case wireCurrency = "currency", scope, complete, capMinor, capScope, fee, taxesMinor, depositsMinor, discountsMinor, observedAt, expiresAt }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(wireCurrency, forKey: .wireCurrency); try values.encode(scope, forKey: .scope); try values.encode(complete, forKey: .complete)
        try values.encode(capMinor, forKey: .capMinor); try values.encode(capScope, forKey: .capScope); try values.encode(fee, forKey: .fee)
        try values.encode(taxesMinor, forKey: .taxesMinor); try values.encode(depositsMinor, forKey: .depositsMinor)
        try values.encode(discountsMinor, forKey: .discountsMinor); try values.encode(observedAt, forKey: .observedAt); try values.encode(expiresAt, forKey: .expiresAt)
    }
}
public struct ShopperShopCandidate: Codable, Equatable, Sendable {
    public let reviewedStoreBasisRevision: Int?
    public let quote: ShopperQuote; public let lines: [ShopperBasketLine]
    public init(quote: ShopperQuote, lines: [ShopperBasketLine], reviewedStoreBasisRevision: Int? = nil) throws {
        guard reviewedStoreBasisRevision.map({ $0 > 0 }) ?? true else { throw ClientError.configuration }
        self.reviewedStoreBasisRevision = reviewedStoreBasisRevision
        guard lines.count <= 200, Set(lines.map(\.lineId)).count == lines.count,
              lines.allSatisfy({ UUID(uuidString: $0.lineId) != nil && !$0.originalItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.originalItem.count <= 240 && (1...10_000).contains($0.packs) && ($0.unitPriceMinor.map { (0...1_000_000_000).contains($0) } ?? true) }) else { throw ClientError.configuration }
        self.quote = quote; self.lines = lines
    }
    public func commandBody() throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: encoded(self)) }
}
public struct SharedMeal: Codable, Equatable, Sendable {
    public var title: String
    public var day: String?
    public var kind: String
    public var portions: Int
    public var protected: Bool
    public var planning: SharedMealPlanning?
    private enum CodingKeys: CodingKey { case title, day, kind, portions, protected, planning }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decode(String.self, forKey: .title)
        day = try values.decode(String?.self, forKey: .day)
        kind = try values.decode(String.self, forKey: .kind)
        portions = try values.decode(Int.self, forKey: .portions)
        protected = try values.decode(Bool.self, forKey: .protected)
        planning = try values.decodeIfPresent(SharedMealPlanning.self, forKey: .planning)
        try planning?.deadline?.validate(day: day)
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(title, forKey: .title)
        // A required null means deliberately unscheduled; an omitted key is malformed.
        try values.encode(day, forKey: .day)
        try values.encode(kind, forKey: .kind)
        try values.encode(portions, forKey: .portions)
        try values.encode(protected, forKey: .protected)
        try values.encodeIfPresent(planning, forKey: .planning)
    }
    public init(title: String, day: String?, kind: String, portions: Int, protected: Bool, planning: SharedMealPlanning? = nil) {
        self.title = title; self.day = day; self.kind = kind; self.portions = portions; self.protected = protected; self.planning = planning
    }
}
public struct SharedMealOccurrence: Codable, Equatable, Identifiable, Sendable {
    public private(set) var completed: Bool? = nil
    public let occurrenceId: UUID
    public let revision: Int
    public let meal: SharedMeal
    public var id: UUID { occurrenceId }
}
public struct SharedMealEdit: Equatable, Sendable {
    public let occurrenceID: UUID
    public let meal: SharedMeal?
    public let proposalID: UUID?
    public var preferenceReview: SharedRecipeReview?
    public var repeatPlanID: UUID?
    public var attendanceReply: AttendanceReplyBasis?
    public var dinnerSwap: Bool?
    public let changeProposalID: UUID?
    public var baseMealRevision: Int?
    public init(occurrenceID: UUID, meal: SharedMeal?, proposalID: UUID? = nil, changeProposalID: UUID? = nil) {
        self.occurrenceID = occurrenceID; self.meal = meal; self.proposalID = proposalID; self.changeProposalID = changeProposalID
    }
    public func commandValue() throws -> JSONValue {
        try meal?.validatePlanning()
        let value = try meal.map { try JSONDecoder().decode(JSONValue.self, from: encoded($0)) } ?? .null
        var fields: [String: JSONValue] = ["occurrenceId": .string(occurrenceID.uuidString.lowercased()), "meal": value]
        fields["baseMealRevision"] = baseMealRevision.map(JSONValue.integer) ?? .null
        if let proposalID { fields["proposalId"] = .string(proposalID.uuidString.lowercased()) }
        if let repeatPlanID { fields["repeatPlanId"] = .string(repeatPlanID.uuidString.lowercased()) }
        if let attendanceReply {
            fields["attendanceReply"] = try JSONDecoder().decode(JSONValue.self, from: encoded(attendanceReply))
        }
        if dinnerSwap == true { fields["dinnerSwap"] = .bool(true) }
        if let preferenceReview { fields["preferenceReview"] = try JSONDecoder().decode(JSONValue.self, from: encoded(preferenceReview)) }
        if let changeProposalID { fields["changeProposalId"] = .string(changeProposalID.uuidString.lowercased()) }
        return .object(fields)
    }
}
public struct ShopperShop: Codable, Equatable, Sendable {
    public private(set) var nextCursor: String? = nil
    public var storeBasisRevision: Int? = nil
    public var storeReviewRequired: Bool? = nil
    public let shopId: String; public let shopRevision: Int; public let authorityEpoch: Int; public let phase: String
    public let meals: [SharedMealOccurrence]?
    public let quote: ShopperQuote; public let lines: [ShopperBasketLine]; public let frozenRevision: Int?; public let placedRevision: Int?
}
public enum ReviewedSameItemTarget: Equatable, Sendable, Encodable {
    case meal(factId: UUID, factRevision: Int)
    case purchase(sourceRequestId: UUID, sourceRequestRevision: Int, lineId: UUID, placedRevision: Int)

    private enum CodingKeys: String, CodingKey { case kind, factId, factRevision, sourceRequestId, sourceRequestRevision, lineId, placedRevision }
    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .meal(let id, let revision):
            try fields.encode("meal", forKey: .kind)
            try fields.encode(id.uuidString.lowercased(), forKey: .factId)
            try fields.encode(revision, forKey: .factRevision)
        case .purchase(let request, let revision, let line, let placed):
            try fields.encode("purchase", forKey: .kind)
            try fields.encode(request.uuidString.lowercased(), forKey: .sourceRequestId)
            try fields.encode(revision, forKey: .sourceRequestRevision)
            try fields.encode(line.uuidString.lowercased(), forKey: .lineId)
            try fields.encode(placed, forKey: .placedRevision)
        }
    }
}
public struct SameItemEvidence: Equatable, Sendable, Codable {
    public let item: String
    public let quantity: String?
    public let sourceLabel: String
    public let exclusions: [String]
    public let reservationPurpose: String?
    public let lineName: String?
    public let packs: Int?
}
public enum RequestPairRelationship: String, Codable, Sendable {
    case sameItem, additionalQuantity
}
public struct ReviewedRequestPair: Codable, Equatable, Sendable {
    public let otherRequestId: UUID
    public let otherRequestRevision: Int
    public let relationship: RequestPairRelationship
    public let operationId: UUID
}
public struct RequestPairEvidence: Codable, Equatable, Sendable {
    public let otherRequestId: UUID
    public let otherRequestRevision: Int
    public let item: String
    public let quantity: String?
    public let authorAlias: String
    public let relationship: RequestPairRelationship
}
public enum ShopperDecision: Equatable, Sendable, Encodable {
    case add(line: ShopperBasketLine, promote: Bool, reviewedPackEvidence: ReviewedRequestPackEvidence? = nil)
    case link(lineID: String, promote: Bool)
    case sameItem(ReviewedSameItemTarget), undoSameItem(operationId: UUID)
    case reviewRequestPair(otherRequestId: UUID, otherRequestRevision: Int, relationship: RequestPairRelationship)
    case undoRequestPair(operationId: UUID)
    case deferRequest, dismiss, handled
    public var choice: String {
        switch self { case .add: return "add"; case .link: return "link"; case .deferRequest: return "defer"
        case .dismiss: return "dismiss"; case .handled: return "handled"
        case .sameItem: return "sameItem"; case .undoSameItem: return "undoSameItem"
        case .reviewRequestPair: return "reviewRequestPair"; case .undoRequestPair: return "undoRequestPair" }
    }
    private enum CodingKeys: String, CodingKey {
        case choice, line, lineId, promote, reviewedPackEvidence, target, operationId
        case otherRequestId, otherRequestRevision, relationship
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(choice, forKey: .choice)
        switch self {
        case .add(let line, let promote, let evidence): try values.encode(line, forKey: .line); try values.encode(promote, forKey: .promote); try values.encodeIfPresent(evidence, forKey: .reviewedPackEvidence)
        case .link(let id, let promote): try values.encode(id, forKey: .lineId); try values.encode(promote, forKey: .promote)
        case .sameItem(let target): try values.encode(target, forKey: .target)
        case .undoSameItem(let id), .undoRequestPair(let id):
            try values.encode(id.uuidString.lowercased(), forKey: .operationId)
        case .reviewRequestPair(let id, let revision, let relationship):
            try values.encode(id.uuidString.lowercased(), forKey: .otherRequestId)
            try values.encode(revision, forKey: .otherRequestRevision)
            try values.encode(relationship, forKey: .relationship)
        default: break
        }
    }
}
public struct ShopperBudget: Codable, Equatable, Sendable {
    public let currency: String; public let totalMinor: Int?; public let overCapMinor: Int?; public let headroomMinor: Int?
    public let status: String; public let scope: String; public let missing: [String]
    public let lowerBoundMinor: Int; public let upperBoundMinor: Int?; public let wholeCheckoutWithinCap: Bool
}
public struct ShopperPreview: Codable, Equatable, Sendable {
    public private(set) var sameItemEvidence: SameItemEvidence? = nil
    public private(set) var requestPairEvidence: RequestPairEvidence? = nil
    public let previewId: String; public let expiresAt: String; public let shopRevision: Int; public let authorityEpoch: Int
    public let requestRevision: Int; public let choice: String; public let before: ShopperBudget; public let after: ShopperBudget
    public let changeMinor: Int?; public let requiresOverageAcceptance: Bool; public let requiresUnknownAcceptance: Bool
    public var base: CommandBase { .init(shopRevision: shopRevision, authorityEpoch: authorityEpoch, requestRevision: requestRevision) }
}
public struct ShopperReceipt: Codable, Equatable, Sendable {
    public private(set) var secondOccurrenceId: UUID? = nil
    public private(set) var amendmentId: UUID? = nil
    public private(set) var placedRevision: Int? = nil
    public private(set) var sourceRequestId: String? = nil
    public private(set) var purchaseOutcome: String? = nil
    public private(set) var recoveryRevision: Int? = nil
    public private(set) var revisionId: UUID? = nil
    public private(set) var occurrenceId: UUID? = nil
    public private(set) var lotId: UUID? = nil
    public private(set) var pantryRevision: Int? = nil
    public private(set) var cookId: UUID? = nil
    public private(set) var grantEpoch: Int? = nil
    public private(set) var copyId: UUID? = nil
    public private(set) var sourceId: UUID? = nil
    public private(set) var supplyRevision: Int? = nil
    public let operationId: String; public let kind: String; public let shopId: String; public let shopRevision: Int
    public let authorityEpoch: Int; public let disposition: String; public let requestId: String?; public let requestRevision: Int?
}

public struct SharedMealPlan: Decodable, Sendable {
    public let phase: String?
    public struct Adult: Decodable, Identifiable, Sendable {
        public let id: UUID
        public let label: String
    }
    public struct Move: Decodable, Identifiable, Sendable {
        public var id: UUID { proposalId }
        public let proposalId: UUID
        public let occurrenceId: UUID
        public let day: String
    }
    public let shopId: UUID
    public let shopRevision: Int
    public let authorityEpoch: Int
    public let grantRevision: Int
    public let shopper: Bool
    public let plannerId: UUID?
    public let adults: [Adult]
    public let meals: [SharedMealOccurrence]
    public let proposals: [Move]
}
struct MealPlanReceipt: Decodable, Sendable { let saved: Bool }

public struct HouseholdShopChoice: Decodable, Identifiable, Sendable {
    public let shopId: UUID
    public var id: UUID { shopId }
    public let createdAt: String
    public let phase: String
    public let role: String
}
public struct HouseholdShopChoices: Decodable, Sendable {
    public let shops: [HouseholdShopChoice]
    public let nextCursor: UUID?
}

public struct ShopperAssignment: Decodable, Sendable {
    public let shopId: UUID
    public let shopRevision: Int
    public let authorityEpoch: Int
    public let shopperId: UUID
    public let phase: String
    public let adults: [SharedMealPlan.Adult]
}
