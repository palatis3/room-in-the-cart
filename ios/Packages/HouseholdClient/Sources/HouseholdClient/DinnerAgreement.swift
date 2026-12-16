import Foundation

/// Only the proposed roster is shared. Individual reactions and the invited
/// planner's availability have no field on the wire.
public struct DinnerAgreementNight: Decodable, Equatable, Identifiable, Sendable {
    public enum Fallback: String, Decodable, CaseIterable, Sendable { case leftovers, noCook, takeout }
    public let day: String
    public let occurrenceId, cookId: UUID?
    public let fallback: Fallback?
    public var id: String { day }

    public init(day: String, occurrenceId: UUID, cookId: UUID) {
        self.day = day
        self.occurrenceId = occurrenceId
        self.cookId = cookId
        fallback = nil
    }
    public init(day: String, fallback: Fallback) {
        self.day = day
        self.fallback = fallback
        occurrenceId = nil
        cookId = nil
    }

    fileprivate var wire: JSONValue {
        var row: [String: JSONValue] = ["day": .string(day)]
        if let occurrenceId, let cookId {
            row["occurrenceId"] = .string(occurrenceId.uuidString.lowercased())
            row["cookId"] = .string(cookId.uuidString.lowercased())
        }
        if let fallback { row["fallback"] = .string(fallback.rawValue) }
        return .object(row)
    }
}

public struct DinnerAgreementPage: Decodable, Equatable, Sendable {
    public enum Phase: String, Decodable, Sendable { case draft, frozen, placed }
    public struct Adult: Decodable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let label: String
    }
    public struct Dinner: Decodable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let revision: Int
        public let label: String
        public let day: String?
        public let fixedDay: Bool
        public func fits(_ night: String) -> Bool { !fixedDay || day == night }
    }
    public struct Agreement: Decodable, Equatable, Sendable {
        public let id, roundId: UUID
        public let expiresAt: String
        public var expiry: Date? { householdTimestamp(expiresAt) }
        public let occurrenceIds: [UUID]
        public let days, shopperDays: [String]
        public let proposal: [DinnerAgreementNight]?
        public let approved: Bool
    }

    public let householdId, shopId, memberId: UUID
    public let shopRevision, authorityEpoch, pairRevision, grantRevision: Int
    public let phase: Phase
    public let shopper: Bool
    public let shopperAdult: Adult
    public let plannerAdult: Adult?
    public let dinners: [Dinner]
    public let agreement: Agreement?
    public let validUntil: String

    public static let maximumDuration: TimeInterval = 192 * 3600

    /// Wire days are civil dates. Expire at the next local midnight, including
    /// the short and long nights around daylight saving changes.
    public static func endOfNight(_ day: String, in zone: TimeZone = .current) -> Date? {
        guard householdReceiptDay(day), let date = householdTimestamp(day + "T12:00:00Z") else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        calendar.timeZone = zone
        guard let local = calendar.date(from: parts), calendar.dateComponents([.year, .month, .day, .hour], from: local) == parts
        else { return nil }
        return calendar.dateInterval(of: .day, for: local)?.end
    }

    public var deadline: Date? {
        guard let end = householdTimestamp(validUntil) else { return nil }
        guard let agreement else { return end }
        return agreement.expiry.map { min($0, end) }
    }

    public func validate(household: UUID, member: UUID, shop: UUID, shopper expectedShopper: Bool,
                         now: Date = Date()) throws {
        guard householdId == household, memberId == member, shopId == shop, shopper == expectedShopper,
              memberId == (shopper ? shopperAdult.id : plannerAdult?.id),
              plannerAdult?.id != shopperAdult.id, sharedMealText(shopperAdult.label, 240),
              plannerAdult.map({ sharedMealText($0.label, 240) }) != false,
              [shopRevision, authorityEpoch, pairRevision, grantRevision].allSatisfy({ $0 >= 0 }),
              let deadline, deadline > now,
              dinners.count <= 100, Set(dinners.map(\.id)).count == dinners.count,
              dinners.allSatisfy({ $0.revision >= 0 && sharedMealText($0.label, 240) && $0.day.map(householdReceiptDay) != false })
        else { throw ClientError.invalidResponse }
        guard let agreement else {
            guard (phase == .draft && shopper && plannerAdult != nil) || dinners.isEmpty else { throw ClientError.invalidResponse }
            return
        }
        guard plannerAdult != nil, (shopper && phase == .draft) || Set(dinners.map(\.id)) == Set(agreement.occurrenceIds),
              validShortlist(agreement.occurrenceIds, days: agreement.days, shopperDays: agreement.shopperDays),
              !agreement.approved || agreement.proposal != nil,
              agreement.proposal.map({ validProposal($0, for: agreement) }) != false else { throw ClientError.invalidResponse }
        if phase != .draft {
            // Once shopping starts neither adult needs the rejected alternatives
            // or the shopper's unused availability to read their schedule.
            guard agreement.approved, let proposal = agreement.proposal,
                  Set(proposal.compactMap(\.occurrenceId)) == Set(agreement.occurrenceIds),
                  Set(proposal.filter { $0.cookId == shopperAdult.id }.map(\.day)) == Set(agreement.shopperDays)
            else { throw ClientError.invalidResponse }
        }
    }

    fileprivate func validShortlist(_ ids: [UUID], days: [String], shopperDays: [String]) -> Bool {
        guard ids.count <= 21, phase != .draft || !ids.isEmpty, Set(ids).count == ids.count,
              (1...7).contains(days.count), Set(days).count == days.count, days.allSatisfy(householdReceiptDay),
              Set(shopperDays).count == shopperDays.count, Set(shopperDays).isSubset(of: days),
              let first = days.min(), let last = days.max(),
              let start = householdTimestamp(first + "T00:00:00Z"), let end = householdTimestamp(last + "T00:00:00Z"),
              end.timeIntervalSince(start) < 7 * 86400 else { return false }
        return ids.allSatisfy { id in
            dinners.contains { meal in meal.id == id && days.contains(where: meal.fits) }
        }
    }

    fileprivate func validProposal(_ rows: [DinnerAgreementNight], for plan: Agreement) -> Bool {
        guard rows.count == plan.days.count, Set(rows.map(\.day)) == Set(plan.days), let plannerAdult else { return false }
        var used = Set<UUID>()
        for row in rows {
            if row.fallback != nil {
                guard row.occurrenceId == nil && row.cookId == nil else { return false }
            } else {
                guard let id = row.occurrenceId, used.insert(id).inserted, plan.occurrenceIds.contains(id),
                      dinners.contains(where: { $0.id == id && $0.fits(row.day) }),
                      row.cookId == plannerAdult.id ||
                        (row.cookId == shopperAdult.id && plan.shopperDays.contains(row.day)) else { return false }
            }
        }
        return true
    }
}

public enum DinnerAgreementAction: Sendable {
    case shortlist(id: UUID, occurrences: [UUID], days: [String], shopperDays: [String], expires: Date)
    case propose([DinnerAgreementNight])
    case approve
    case withdraw

    public func request(on page: DinnerAgreementPage, now: Date = Date(), zone: TimeZone = .current) throws -> [String: JSONValue] {
        guard let planner = page.plannerAdult, let end = page.deadline, end > now else { throw ClientError.accessEnded }
        if page.phase != .draft {
            guard case .withdraw = self else { throw ClientError.configuration }
        }
        if case let .shortlist(id, occurrences, days, shopperDays, expires) = self {
            guard page.shopper, page.agreement == nil, expires > now, expires.timeIntervalSince(now) <= DinnerAgreementPage.maximumDuration,
                  let first = days.min(), let last = days.max(),
                  let firstEnd = DinnerAgreementPage.endOfNight(first, in: zone), firstEnd > now,
                  DinnerAgreementPage.endOfNight(last, in: zone) == expires,
                  page.validShortlist(occurrences, days: days, shopperDays: shopperDays) else { throw ClientError.configuration }
            return ["action": .string("shortlist"), "id": .string(id.uuidString.lowercased()),
                    "plannerId": .string(planner.id.uuidString.lowercased()),
                    "shopRevision": .integer(page.shopRevision), "authorityEpoch": .integer(page.authorityEpoch),
                    "pairRevision": .integer(page.pairRevision), "grantRevision": .integer(page.grantRevision),
                    "expiresAt": .string(ISO8601DateFormatter().string(from: expires)),
                    "occurrenceIds": .array(occurrences.map { .string($0.uuidString.lowercased()) }),
                    "days": .array(days.map(JSONValue.string)), "shopperDays": .array(shopperDays.map(JSONValue.string))]
        }
        guard let plan = page.agreement else { throw ClientError.configuration }
        var fields: [String: JSONValue] = ["id": .string(plan.id.uuidString.lowercased()),
                                            "roundId": .string(plan.roundId.uuidString.lowercased())]
        switch self {
        case .shortlist: throw ClientError.configuration
        case .propose(let rows):
            guard !page.shopper, plan.proposal == nil, page.validProposal(rows, for: plan) else { throw ClientError.configuration }
            fields["action"] = .string("propose")
            fields["proposal"] = .array(rows.map(\.wire))
        case .approve:
            guard page.shopper, !plan.approved, let rows = plan.proposal else { throw ClientError.configuration }
            fields["action"] = .string("approve")
            fields["proposal"] = .array(rows.map(\.wire))
        case .withdraw:
            fields["action"] = .string("withdraw")
        }
        return fields
    }

    fileprivate func confirmed(_ current: DinnerAgreementPage, after previous: DinnerAgreementPage) -> Bool {
        guard current.plannerAdult == previous.plannerAdult, current.shopperAdult == previous.shopperAdult,
              current.authorityEpoch == previous.authorityEpoch, current.pairRevision == previous.pairRevision,
              current.grantRevision == previous.grantRevision else { return false }
        guard let plan = current.agreement else {
            if case .withdraw = self { return true }
            return false
        }
        switch self {
        case let .shortlist(id, occurrences, days, shopperDays, expires):
            return plan.id == id && Set(occurrences) == Set(plan.occurrenceIds) && days.sorted() == plan.days.sorted()
                && shopperDays.sorted() == plan.shopperDays.sorted()
                && plan.expiry == householdTimestamp(ISO8601DateFormatter().string(from: expires))
        case .propose(let rows):
            return plan.roundId == previous.agreement?.roundId && plan.id == previous.agreement?.id && rows == plan.proposal
        case .approve:
            return plan.roundId == previous.agreement?.roundId && plan.id == previous.agreement?.id
                && plan.proposal == previous.agreement?.proposal && plan.approved
        case .withdraw: return false
        }
    }
}

/// Constructed only by the live, enrolled service. The review cannot move to
/// a replacement enrollment, device, member or selected shop.
public struct DinnerAgreementSession: Equatable, Sendable {
    fileprivate let actor: AdultShopRequestSession
}

extension HouseholdService {
    public func dinnerAgreementSession(_ scope: HouseholdBootstrap) throws -> DinnerAgreementSession {
        guard scope.selectionRequired != true, let shopID = scope.shopId.flatMap(UUID.init(uuidString:)),
              scope.capabilities.contains("dinner_agreement"),
              scope.role == "shopper" || scope.capabilities.contains("meal_proposals") else { throw ClientError.accessEnded }
        _ = try sharedDemandContext(shopID: shopID)
        return try .init(actor: adultShopRequestSession(scope, shopID: shopID))
    }

    public func dinnerAgreement(in session: DinnerAgreementSession) async throws -> DinnerAgreementPage {
        try await agreementRequest(session, body: nil)
    }

    public func updateDinnerAgreement(in session: DinnerAgreementSession, reviewed: DinnerAgreementPage,
                                      action: DinnerAgreementAction) async throws -> DinnerAgreementPage {
        try checkAgreement(reviewed, actor: session.actor)
        let response = try await agreementRequest(session, body: encoded(action.request(on: reviewed)))
        guard action.confirmed(response, after: reviewed) else { throw ClientError.invalidResponse }
        return response
    }

    private func checkAgreement(_ page: DinnerAgreementPage, actor: AdultShopRequestSession) throws {
        try page.validate(household: actor.device.householdID, member: actor.device.memberID,
                          shop: actor.shopID, shopper: actor.shopper)
    }

    private func agreementRequest(_ session: DinnerAgreementSession, body: Data?) async throws -> DinnerAgreementPage {
        let actor = session.actor
        guard actor.generation == generation, try currentHouseholdDeviceSession() == actor.device else { throw ClientError.accessEnded }
        _ = try sharedDemandContext(shopID: actor.shopID)
        let shop = actor.shopID.uuidString.lowercased()
        let page: DinnerAgreementPage = try await perform("shops/\(shop)/dinner-agreement",
            method: body == nil ? "GET" : "POST", body: body, reportingShopID: shop)
        try checkAgreement(page, actor: actor)
        return page
    }
}
