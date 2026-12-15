import Foundation

public struct HomeItemChecks: Decodable, Sendable {
    public enum Answer: String, Codable, Sendable, CaseIterable { case enough, low, unsure }
    public enum Decision: String, Codable, Sendable { case buy, skip }
    public struct Adult: Identifiable, Decodable, Sendable, Equatable {
        public let id: UUID
        public let label: String
    }
    public struct Check: Identifiable, Decodable, Sendable, Equatable {
        public let id: UUID
        public let adult: Adult
        public let item, askedAt, expiresAt: String
        public let answer: Answer?
        public let count: Int?
        public let answeredAt: String?
        public let decision: Decision?
        public var asked: Date? { HistoryValidation.date(askedAt) }
        public var answered: Date? { answeredAt.flatMap(HistoryValidation.date) }
        public var expiry: Date? { HistoryValidation.date(expiresAt) }
    }

    public let shopId: UUID
    public let authorityEpoch: Int
    public let shopper: Bool
    public let recipients: [Adult]
    public let checks: [Check]
    public let validUntil: String
    public var deadline: Date? { HistoryValidation.date(validUntil) }

    public static func validItem(_ item: String) -> Bool {
        !item.isEmpty && item.utf16.count <= 120 && item == item.trimmingCharacters(in: .whitespacesAndNewlines)
            && item.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
    public func existing(item: String) -> Check? {
        func key(_ value: String) -> String {
            value.precomposedStringWithCompatibilityMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        }
        return checks.first { key($0.item) == key(item) }
    }
    func validate(in session: AdultShopRequestSession) throws {
        let me = session.device.memberID
        guard shopId == session.shopID, shopper == session.shopper, authorityEpoch >= 0, let deadline,
              shopper || recipients.isEmpty, Set(recipients.map(\.id)).count == recipients.count,
              recipients.allSatisfy({ $0.id != me && !$0.label.isEmpty }),
              Set(checks.map(\.id)).count == checks.count, checks.count <= 24 else { throw ClientError.invalidResponse }
        for row in checks {
            guard Self.validItem(row.item), !row.adult.label.isEmpty, row.adult.id != me,
                  shopper ? recipients.contains(row.adult) : row.decision == nil,
                  let asked = row.asked, let expiry = row.expiry, expiry >= deadline, expiry > asked,
                  expiry.timeIntervalSince(asked) <= 7200, (row.answer == nil) == (row.answeredAt == nil),
                  row.count.map({ (0...9999).contains($0) }) ?? true else { throw ClientError.invalidResponse }
            if row.answer != nil {
                guard let date = row.answered, date >= asked, date < expiry else { throw ClientError.invalidResponse }
            } else if row.count != nil || row.decision != nil { throw ClientError.invalidResponse }
        }
    }
}

extension HouseholdService {
    private func homeChecks(_ session: AdultShopRequestSession, body: [String: JSONValue]?) async throws -> HomeItemChecks {
        guard session.homeItemChecks, session.generation == generation,
              try currentHouseholdDeviceSession() == session.device else { throw ClientError.accessEnded }
        let shop = session.shopID.uuidString.lowercased()
        let page: HomeItemChecks = try await perform("shops/\(shop)/home-item-checks", method: body == nil ? "GET" : "POST",
                                                   body: try body.map(encoded), reportingShopID: shop)
        guard session.generation == generation, try currentHouseholdDeviceSession() == session.device else { throw ClientError.accessEnded }
        try page.validate(in: session)
        return page
    }
    public func fetchHomeChecks(in session: AdultShopRequestSession) async throws -> HomeItemChecks {
        try await homeChecks(session, body: nil)
    }

    public func askHomeCheck(in session: AdultShopRequestSession, page: HomeItemChecks, id: UUID,
                             recipient: HomeItemChecks.Adult, item: String) async throws -> HomeItemChecks {
        try page.validate(in: session)
        guard page.shopper, page.recipients.contains(recipient), (page.deadline ?? .distantPast) > Date(),
              HomeItemChecks.validItem(item), page.existing(item: item) == nil else { throw ClientError.configuration }
        return try await homeChecks(session, body: [
            "action": .string("ask"), "id": .string(id.uuidString.lowercased()), "item": .string(item),
            "recipientId": .string(recipient.id.uuidString.lowercased()), "recipientLabel": .string(recipient.label),
            "authorityEpoch": .integer(page.authorityEpoch), "reviewed": .bool(true), "validUntil": .string(page.validUntil)
        ])
    }

    public func replyHomeCheck(in session: AdultShopRequestSession, check: HomeItemChecks.Check,
                               answer: HomeItemChecks.Answer, count: Int?) async throws -> HomeItemChecks {
        guard !session.shopper, check.answer == nil, (check.expiry ?? .distantPast) > Date(),
              count.map({ (0...9999).contains($0) }) ?? true else { throw ClientError.configuration }
        var body: [String: JSONValue] = ["action": .string("answer"), "id": .string(check.id.uuidString.lowercased()),
                                         "answer": .string(answer.rawValue)]
        if let count { body["count"] = .integer(count) }
        return try await homeChecks(session, body: body)
    }

    public func decideHomeCheck(in session: AdultShopRequestSession, check: HomeItemChecks.Check,
                                decision: HomeItemChecks.Decision) async throws -> HomeItemChecks {
        guard session.shopper, let answer = check.answer, let time = check.answeredAt, check.decision == nil,
              (check.expiry ?? .distantPast) > Date() else { throw ClientError.configuration }
        return try await homeChecks(session, body: [
            "action": .string("decide"), "id": .string(check.id.uuidString.lowercased()),
            "answer": .string(answer.rawValue), "answeredAt": .string(time), "decision": .string(decision.rawValue)
        ])
    }

    public func withdrawHomeCheck(in session: AdultShopRequestSession, id: UUID) async throws -> HomeItemChecks {
        try await homeChecks(session, body: ["action": .string("withdraw"), "id": .string(id.uuidString.lowercased())])
    }
}
